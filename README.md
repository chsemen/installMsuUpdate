# installMsuUpdate
Installs updates in MSU format from a network folder based on a list of KB articles from the registry or file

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


