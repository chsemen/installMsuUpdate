<#
1. The script reads a kb list in kb123456 format from the registry or file, searches the network folder for files with updates in mru format.
In the registry, kb entries are searched in the HKLM branch:\SOFTWARE\Your organization\ImportMsuUpdate, this path can be redefined via the regPath parameter.
In the specified branch, the elements are read, the values of which are represented as one or more kb names separated by a comma.
If the item name has the Ticket_<number> format, then the ticket number is written to the log for each kb, i.e. it is advisable to specify the item names in this format.
For example
[HKEY_LOCAL_MACHINE\SOFTWARE\Your organization\ImportMsuUpdate]
"Ticket_654624"="kb2973201, kb3133690, kb3133691"
"Ticket_654625"="kb3133690, kb2973201"
If the -kbListFileName <file name> parameter is specified, then reading from the registry is not performed.
2. The update number is extracted from the kb name, for example, kb3133690.
The script checks whether the update is installed on the machine, if not, an attempt is made to install it.
3. The update file is searched for in the \\yourdomain.com\NETLOGON\Production\msu_updates folder and can be redefined via the -msuFolder parameter.
The name of the mru file must contain the name of the article, for example, for kb3133690, one of the valid files has the name
windows8.1-kb3133690-x64_97414f60779d3d1f15ca1779bd27fd1762bfaad5.msu
4. In case of failure, the file name, date and time of writing to it are recorded in installMsuUpdate.lockedMsuFiles and on subsequent
runs the script does not attempt to install this update.
It is assumed that the script is periodically run from the scheduler and blocking unsuccessful updates allows you not to waste resources.
5. The -dontCheckLockFile parameter allows you to ignore previous unsuccessful update attempts, i.e. data 
in installMsuUpdate.lockedMsuFiles are ignored.
Adding registry values to the GPO:
$params = @{
    Name      = 'Production msu install 654624'
    Context   = 'Computer'
    Action    = 'Update'
    Key       = 'HKEY_LOCAL_MACHINE\SOFTWARE\Your organization\ImportMsuUpdate'
    ValueName = 'Ticket_123456'
    Value     = 'kb2973201'
    Type      = 'String'
}
Set-GPPrefRegistryValue @params
#>

<#
Requirements: 
Powershell 4.0

.SYNOPSIS
Installs the update in msu format on the local host.

.DESCRIPTION
The script reads the list of KB articles from the registry (the branch is set by the parameter -regPath) or from a file (parameter -kbListFileName).
Then the script checks whether an update corresponding to the KB article has been installed, and if not, the script searches for updates in the MSU format in the network folder (parameter -msuFolder) and tries to install them.
If the installation fails, the script saves the name of the update file and its timestamp in the external installMsuUpdate.lockedMsuFiles file and does not attempt to install this update file during subsequent runs.
The -dontCheckLockFile parameter disables checking files of previous unsuccessful installations.

.INPUTS
The script reads the registry and the network folder with updates in MSU format

.OUTPUTS
Install updates.

.PARAMETER msuFolder
The path to the folder with the update in MSU format. By default \\yourdomain.com\NETLOGON\Production\msu_updates

.PARAMETER regPath
The path in the registry to the items named KB articles. Each element can be the name of an article or a list of articles separated by a comma. The element name can include the ticket number if it matches the mask 'Ticket_<number>. By default value HKLM:\SOFTWARE\Your organization\ImportMsuUpdate'

.PARAMETER kbListFileName
Specifies to read the names of KB articles from the file, the registry is not readable in this case.

.PARAMETER  dontCheckLockFile
Disables checking files of previous unsuccessful installations.

.PARAMETER  help
Show usage.

.PARAMETER  WhatIf
Drain run of the script.

.EXAMPLE
.\installMsuUpdate.ps1 
Reads a list of KB articles from the default registry branch and installs updates from the default folder

.EXAMPLE
.\installMsuUpdate.ps1 -msuFolder "\\yourdomain.com\NETLOGON\Production\msu_updates_dir" -regPath "HKLM:\SOFTWARE\Your organization\ImportMsuUpdate" 
Reads the specified registry branch and installs updates from the specified folder

.EXAMPLE
.\installMsuUpdate.ps1 -dontCheckLockFile 
Ignore checking files of previous unsuccessful installations.

.EXAMPLE
.\installMsuUpdate.ps1 -kbListFileName testKbListFile.txt 
Do not read the registry, read the list of KB articles from the file

.EXAMPLE
.\installMsuUpdate.ps1 -WhatIf
Drain run of the script.

#>

    param (
        [string]
        $msuFolder="\\yourdomain.com\NETLOGON\Production\msu_updates",

        [string]
        $regPath="HKLM:\SOFTWARE\Your organization\ImportMsuUpdate",

        [string]
        $kbListFileName,

        [switch]
        $dontCheckLockFile=$false,

        [switch]
        $help,

        #[Parameter(HelpMessage = "Drain run.")]
        [switch]
        $WhatIf=$false
    )

# добавление строки в файл с логом. Имя файла $script:LogFileName
function LogWriteT([string]$s, [boolean]$bWriteToHost=$false) 
{
    $s = (Get-Date).toString($dateTimeFormat) + ": " + $s
    
    $s | out-file $script:LogFileName -Append
    if ($bWriteToHost) {
      Write-Host $s
    }

}

# выполнение внешней программы с перехватом потока вывода и кода возврата
Function Execute-Command ($commandTitle, $commandPath, $commandArguments)
{
  Try {
    $pinfo = New-Object System.Diagnostics.ProcessStartInfo
    $pinfo.FileName = $commandPath
    $pinfo.RedirectStandardError = $true
    $pinfo.RedirectStandardOutput = $true
    $pinfo.UseShellExecute = $false
    $pinfo.Arguments = $commandArguments
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $pinfo
    $p.Start() | Out-Null
    [PSCustomObject]@{
        commandTitle = $commandTitle
        stdout = $p.StandardOutput.ReadToEnd()
        stderr = $p.StandardError.ReadToEnd()
        ExitCode = $p.ExitCode
    }
    $p.WaitForExit()
  }
  Catch {
    [PSCustomObject]@{
        commandTitle = $commandTitle
        stdout = ""
        stderr = $_
        ExitCode = -1
    }
  }
}

# Распаковывает $msuFile во временный каталог $sTempPath программой expand.
# Устанавливает обновление из cab-файла (в msu файле два cab файла, один
# wsusscan.cab, второй само обновление) с помощью DISM. 
# wusa.exe не возвращает ошибок при неудачном обновлении.
# Add-WindowsPackage нет в старых версия ps
function installMsu([string]$msuFile, [string]$sTempPath, [string]$kb)
{
    LogWriteT "Installing $KB from $msuFile" $true
    # проверка, что обновление подписано
    $sign = Get-AuthenticodeSignature $msuFile 
    if ($sign.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
        LogWriteT "Signature error in $msuFile" $true
        return $false
    }
    LogWriteT "expand $msuFile to $sTempPath" $true

    #$bError = $false
    try {
        rm (join-path $sTempPath "*.*") -Force
    }
    catch {
        LogWriteT "Cannot clear $($sTempPath): $($_ | out-string)" $true
        return $false
    }

    $exe = "expand.exe"
    #$prm = "-f:*", ($msuFile+"_"), $sTempPath
    $prm = "-f:*", $msuFile, $sTempPath
    $res = Execute-Command $exe $exe $prm
    if ($res.ExitCode -ne 0) {
        LogWriteT "Cannot expand $msuFile to $($sTempPath): ExitCode=$($res.ExitCode), output=$($res.stdout)" $true
        rm (join-path $sTempPath "*.*") -Force -ErrorAction SilentlyContinue
        return $false
    }
    # Проверяем, что это именно обновление, относящееся к KB.
    # В xml-файле внутри обновления должна быть указана KB.
    $xmlFiles = ls (join-path $sTempPath "*.xml") -ErrorAction SilentlyContinue| ? {$_.Name -like "*$($kb)*"}
    if (!$xmlFiles) {
        LogWriteT "Cannot find *$($kb)*.xml in $msuFile" $true
        return $false
    }
    try {
        $xml = [xml](Get-Content $xmlFiles)
        $name = $xml.unattend.servicing.package.assemblyIdentity.name
        if ($name -notlike "*$($kb)*") {
          LogWriteT "$($xmlFiles.Name) is not like *$($kb)* in unattend.servicing.package.assemblyIdentity.name in $($xmlFiles.Name) in $msuFile" $true
          return $false    
        }
    }
    catch {
        LogWriteT "Cannot find unattend.servicing.package.assemblyIdentity.name in $($xmlFiles.Name) in $msuFile : $_" $true
        return $false    
    }

    $cabFiles = ls (join-path $sTempPath "*.cab") | ? {$_.Name -ne "wsusscan.cab"}
    if (!$cabFiles) {
        LogWriteT "Cannot find *.cab (excluding wsusscan.cab) in $msuFile" $true
        return $false
    }
    elseif (($cabFiles | measure | select -ExpandProperty count) -gt 1) {
        LogWriteT "Too many *.cab (excluding wsusscan.cab) in $msuFile" $true
        return $false
    }
    else {
        $cabFile = $cabFiles | select -first 1 | select -ExpandProperty FullName
        $exe="DISM.exe"
        $prm = "/Online",  "/Add-Package",  "/PackagePath:$($cabFile)", "/quiet", "/norestart"
        if (!$WhatIf) {
        try {                
            # wusa вообще не возвращает кодов ошибок
            #Start-Process -FilePath "wusa.exe" -ArgumentList "$localFile /quiet /norestart" -Wait 
            # wusa /uninstall $localFile /quiet /norestart
            # Start-Process не дает получить выходной поток, только $process.ExitCode
            # $process=Start-Process -FilePath "DISM.exe" -ArgumentList "/Online /Add-Package /PackagePath:$($cabFile) /quiet /norestart" -Wait -PassThru
            # Add-WindowsPackage does not work with powershell 4
            # Add-WindowsPackage -Online -PackagePath $cabFile -NoRestart
            LogWriteT "$exe $($prm -join ' ')" $true
            $res = Execute-Command "dism.exe" $exe $prm
            #3010 - все хорошо, 775 - пакет не предназначен для этой версии ОС, 3 - не найден файл с патчем
            if ($res.ExitCode -eq 3010) {
                LogWriteT "Installation completed" $true
            }
            else {
                LogWriteT "Installation failed: ExitCode=$($res.ExitCode), output=$($res.stdout) " $true
                return $false
            }
            #$res = . $exe $prm
            #$code=$?                
            #LogWriteT "code(`$?)': $code, output: $res" $true
            #if ($code -eq $false -and ($res | out-string) -eq '') {
            #    LogWriteT "Installation completed" $true
            #}
            #else {
            #    LogWriteT "Installation failed: $res" $true
            #    $bError = $true                    
            #}
        }
        catch {
            LogWriteT "Installation failed: $($_ | out-string)" $true
            return $false
        }
        }
        else {
            LogWriteT "WhatIf: $exe $($prm -join ' ')" $true
        }
    }
    return $true

}

# ищет msu файл с обновлением по имени статьи, предполагается, что имя файла содержит имя статьи, 
# например, windows6.1-kb2973201-x64_15cd6f4d6651b3afefa3c000263b8f4b8532f79f.msu
function getMsuFilesForKB([string]$kb, [string]$msuFolder)
{
  $fileList = ls (join-path $msuFolder "*.msu")
  $fileList | ? {$_.name -like "*$($kb)*"}
}

# Загружает список заблокированных обновлений, которые ставились ранее и их не удалось установить
function loadLockedMsu([string]$lockFileName)
{
  $list = Get-Content $lockFileName -ErrorAction SilentlyContinue
  $script:msuLockTable = @()
  $iLine = 0
  foreach ($s in $list) {
    $iLine += 1
    if ($s -match "(?<Name>\S+), \s*LastWriteTime \s*(?<LastWriteTime>.+), \s*Failure time \s*(?<FailureTime>.+)") {
       try {
          $LastWriteTime = [datetime]::parseExact($matches["LastWriteTime"], $dateTimeFormat, $null)
        }
        catch {
            LogWriteT "Cannot parse LastWriteTime at line $iLine from $($matches['LastWriteTime'])" $true
            continue
        }
       try {
          $FailureTime = [datetime]::parseExact($matches["FailureTime"], $dateTimeFormat, $null)
        }
        catch {
            LogWriteT "Cannot parse LastWriteTime at line $iLine from $($matches['FailureTime'])" $true
            continue
        }

        $script:msuLockTable += [PSCustomObject]@{
            Name = $matches["Name"]
            LastWriteTime = $LastWriteTime
            FailureTime = $FailureTime
        }
    } 
    else {
        LogWriteT "Cannot parse line $iLine : $s" $true
    }
  }
}

# добавлет блокированное обновление в файл и локальный список
# Вмести с именем файла фиксируется время последней записи в файл и время, когда произведена блокировка.
function addMsuInstallLock([System.IO.FileInfo]$file)
{
    "$($file.Name), LastWriteTime $($file.LastWriteTime.ToString($dateTimeFormat)), Failure time $((date).ToString($dateTimeFormat))" | out-file $lockFileName -Append
    $script:msuLockTable += [PSCustomObject]@{
        Name = $file.Name
        LastWriteTime = $file.LastWriteTime
        FailureTime = date
    }
}

# проверяет разрешено ли устанавливать файл с обновлением (не заблокирован ли он)
function isMsuAllowedToInstall([System.IO.FileInfo]$file)
{
  $res = $script:msuLockTable | ? {$_.Name -eq $file.Name -and (($_.LastWriteTime - $file.LastWriteTime) | select -ExpandProperty TotalSeconds) -lt 2}  
  return $res -eq $null   
}

# Cчитывает из ветки $regPath реестра список элементов, каждый из которых 
# является именем статьи с обновлением или списком таких статей, разделенных запятой,
# допускается пробем после запятой, т.е. в именах статей отбрасываются лишние пробелы.
# Если имена элементов из ветки $regPath соотвествую маске "Ticket_(?<ticket>\d+)",
# фиксируется номер  тикета, а дальше в лог при установке обновления записывается этот номер тикета.
function getKBTicketListFromRegistry([string]$regPath) 
{    
    $properties = Get-Item -path $regPath -ErrorAction SilentlyContinue | select -Expand Property
    #>reg QUERY "HKEY_LOCAL_MACHINE\SOFTWARE\Your organization\ImportMsuUpdate"
    $list=@()
    foreach ($p in $properties) {
        #$value = Get-ItemPropertyValue -Path $regPath -Name $p
        $item = Get-Item -path $regPath 
        $value = $item.GetValue($p)
        $kbList = $value -split "," | % {$_.Trim()} | ? {$_}
        $ticket = ""
        if ($p -match "Ticket_(?<ticket>\d+)") {
            $ticket = $matches["ticket"]
        }
        $kbList | % {
            $list += [PSCustomObject]@{
                kb = $_
                ticket = $ticket
            }
        }
    }
    $list
}

# считывает список статей из файла
function getKBTicketListFromFile($kbListFileName)
{
    $lines = Get-Content $kbListFileName -ErrorAction SilentlyContinue
    $lines = $lines | % {$_.Trim()} | ? {$_}
    $list=$lines | % {
            [PSCustomObject]@{
                kb = $_
                ticket = ""
            }
    }

    $list
}

####################################
Set-PSDebug -strict
Set-StrictMode -version 2

$exePath=split-path $SCRIPT:MyInvocation.MyCommand.Path -parent
$scriptName=split-path $SCRIPT:MyInvocation.MyCommand.Path -leaf

if ($help) {
  #Get-help ".\$($scriptName)" -detailed
  Get-help ".\$($scriptName)" -full
  exit 1
}
$bDebug = $false
if ($bDebug) {
  $dontCheckLockFile = $true
}
#$WhatIf=$true
#$WhatIf=$false
$bError = $false
$dateTimeFormat = "HH:mm:ss dd/MM/yyyy"
#$msuFolder = "\\yourdomain.com\NETLOGON\Production\msu_updates"
#$regPath="HKLM:\SOFTWARE\Your organization\ImportMsuUpdate"

$workDir=$env:TEMP
$sTempPath = join-path $exePath (get-date).ToString("yyyyMMddTHHmmssZ")
$workDir=$exePath
$logFileName = Join-Path $workDir ([io.path]::GetFileNameWithoutExtension($scriptName) + ".log")

LogWriteT "=== Start of work ===" $true
$lockFileName = join-path $workDir ([io.path]::GetFileNameWithoutExtension($scriptName) + ".lockedMsuFiles")
loadLockedMsu $lockFileName

mkdir $sTempPath | Out-Null


if ($WhatIf) {
  LogWriteT "WhatIf mode" $true
}

#$kbList = "kb3133690", "kb2973201"
#$kbTicketList = $kbList | % {[PSCustomObject]@{kb = $kb; ticket = "12345"}}

# считываем список статей из файла или реестра
if ($kbListFileName) {
    $kbTicketList = getKBTicketListFromFile $kbListFileName
}
else {
    $kbTicketList = getKBTicketListFromRegistry $regPath
}

LogWriteT "MSU source dir $msuFolder" $true 
foreach ($kbTicket in $kbTicketList) { 
    $kb = $kbTicket.kb
    $s  = "Processing $KB"
		# номер тикета, если есть, выводим в лог
    if ($kbTicket.ticket) {
        $s += " ticket $($kbTicket.ticket)"
    }
    LogWriteT $s $true
		# проверка, установлено ли обновление ранее
    if (Get-Hotfix -Id $KB -ErrorAction SilentlyContinue)  {        
        LogWriteT "$KB is already installed" $true
        continue
    }
		# список файлов msu с обнолением по имени статьи
    $fileList = getMsuFilesForKB $kb $msuFolder
    if (!$fileList) {
        LogWriteT "Cannot find any files in $msuFolder for $KB" $true
        $bError = $true
    }
    foreach ($file in $fileList) { 
        $msuFileName = $file.FullName
				# проверяем не заблокирован ли файл для установки
				# dontCheckLockFile позволяет обойти проверку блокировок
        if (!$dontCheckLockFile) {
            if (!(isMsuAllowedToInstall $file)) {
                LogWriteT "$($file.Name) installation have failed earlier. Now MSU is excluded from install. Please see $lockFileName" $true
                continue
            }
        }
        # устанавливаем обновление
        $res = installMsu $msuFileName $sTempPath $kb
				# если не получилось фиксируем файлы, чтобы в следующий раз не пытаться его ставить
        if (!$res) {
            $bError = $true
						addMsuInstallLock $file
        }        
    }
}

try {
    rm (join-path $sTempPath "*.*") -Force
}
catch {
    LogWriteT "Cannot clear $($sTempPath): $($_ | out-string)" $true
}

rmdir $sTempPath
LogWriteT "=== End of work ===" $true
if ($bError) {
    exit 1
}

