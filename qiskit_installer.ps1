# ==============================================================================
# QIWI - Qiskit Installer for Windows
# 
# (C) 2026 Yonsei University ELC Lab, and other contributors.
# 
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
# 
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
# 
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.
# ==============================================================================

# ==================================================
# ================ GLOBAL VARIABLES ================
# ==================================================
$QISKIT_WINDOWS_INSTALLER_VERSION = '0.1.17'


# Stop the script when a cmdlet or a native command fails
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

# pyenv.bat runs 'chcp 65001'. When that changes the code page of the console
# (e.g. from 949 on Korean Windows), the console clears its whole buffer and
# the earlier output can no longer be scrolled back to. Switching to UTF-8 here,
# before anything is printed, makes pyenv's chcp a no-op later on.
try {
    $null = cmd.exe /c 'chcp 65001 >nul 2>&1'
} catch {
    # Not fatal: at worst the console is cleared once when pyenv runs
}

$CPU_ARCHITECTURE_CODE = [int](Get-CimInstance Win32_Processor | Select-Object -First 1).Architecture

# Mapping of CPU Architecture Codes to Names
$archMap = @{
    0  = "x86"
    1  = "MIPS"
    2  = "Alpha"
    3  = "PowerPC"
    5  = "ARM"
    6  = "Itanium"
    9  = "x86-64"
    12 = "ARM64"
}

# Get the architecture string from the map based on the CPU architecture code
$CPU_ARCHITECTURE = $archMap[$CPU_ARCHITECTURE_CODE]

# Check if the architecture is valid
if (-not $CPU_ARCHITECTURE) {
    $err_msg = (
            "Unsupported CPU architecture code '$CPU_ARCHITECTURE_CODE'.",
            "Manual intervention required"
            ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg
}

$PYTHON_VERSION = '3.12.2' # 3.13 not working because ray requires Python 3.12


switch ($CPU_ARCHITECTURE) {
    'x86'   { $PYTHON_VERSION = "$PYTHON_VERSION-win32" }   # For x86 systems, use the win32 version
    'x86-64' { $PYTHON_VERSION = $PYTHON_VERSION }           # For x86-64 systems, no change needed
    'ARM64' { $PYTHON_VERSION = $PYTHON_VERSION }      # For ARM64 systems, use the arm version
    default {
        $err_msg = (
            "Unsupported CPU architecture '$CPU_ARCHITECTURE' for Python installation.",
            "Manual intervention required"
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg
    }
}




# Minimum required version for Microsoft Visual C++ Redistributable (MVCR)
$MVCR_MIN_VERSION = [System.Version]"14.42.34438.0"



# Top-level folder of installer to keep files other than the venvs:
$ROOT_DIR = Join-Path ${env:LOCALAPPDATA} -ChildPath 'qiskit_windows_installer'

# Log file name and full path and name to the log:
$LOG_DIR = Join-Path $ROOT_DIR -ChildPath 'log'
$LOG_FILE = Join-Path $LOG_DIR -ChildPath 'log.txt'
$USER_CODE_CMD = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\bin\code.cmd"
$USER_CODE_EXE = "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe"
$SYS_CODE_EXE = "C:\Program Files\Microsoft VS Code\Code.exe"
$SYS_CODE_CMD = "C:\Program Files\Microsoft VS Code\bin\code.cmd"
$global:CODE_CMD = $null
$global:CODE_EXE = $null
$PYENV_EXE = "$env:USERPROFILE\.pyenv\pyenv-win\bin\pyenv.bat"
$PYENV_PYTHON_EXE = Join-Path $env:USERPROFILE ".pyenv\pyenv-win\versions\$PYTHON_VERSION\python.exe"

# Unattended mode, used by CI (.github/workflows/test.yml):
# QIWI_UNATTENDED=1      .. no config window, no "Press Enter" prompt, no final sleep
# QIWI_QISKIT_VERSION    .. Qiskit version to install, e.g. '2.4.2' (required when unattended)
# QIWI_CONFIG_URL        .. base URL of the requirements files (curl syntax, file:/// works)
$UNATTENDED = ($env:QIWI_UNATTENDED -eq '1')
$CONFIG_URL = 'https://raw.githubusercontent.com/ket-q/qiskit_windows_installer/refs/heads/main/resources/config'
if ($env:QIWI_CONFIG_URL) { $CONFIG_URL = $env:QIWI_CONFIG_URL.TrimEnd('/') }





# Flag to keep track whether our log file is already in place and ready to
# be used. Initially this flag is $false. It will be set to $true as soon
# as the $LOG_FILE is known to exist.
$log_up = $false
$log_cache = ""
$first_time_log_up = $true


# ===================================================
# ================ UTILITY FUNCTIONS ================
# ===================================================

function Output {
<#
.SYNOPSIS
Take a string and write it to the target location(s).

.PARAMETER msg
The string to write out

.PARAMETER target

A string containing the target(s) to write to. Possible targets
include the console (via Write-Host), and the logfile $LOG.

'c' .. write to console only
'f' .. write to logfile only
'cf .. write to both console and logfile (default)
'n' .. discard $msg (may be useful to supress logs without requiring an if
        statement with the caller)

Note that the logfile only becomes accessible once our $ROOT_DIR folder
structure is set up. Until then, logs to the logfile are simply discarded.
(Depending on $log_up.)
#>
    param(
        [Parameter(
            Mandatory=$true,
            Position=0
        )]
        [string]
        $msg,

        [Parameter(
            Mandatory=$false,
            Position=1
        )]
        [ValidateSet('c', 'f', 'cf', 'n')]
        [string]
        $target='cf'  # default value
    )

    # Write to console
    if ( ($target -eq 'c') -or ($target -eq 'cf') ) {
        Write-Host $msg
    }

    # Write to logfile
    if ( ($target -eq 'f') -or ($target -eq 'cf') ) {
        # Can only log if the logfile is in place


        if ($log_up) {

            # If the log just got up, we need to write the buffer into it.
            # On the first time this condition is true, add the content of $log_cache to $LOG_FILE.

            if ($global:first_time_log_up -eq $true) {
                Set-Content $LOG_FILE -Value $global:log_cache
                $global:first_time_log_up = $false
            }

            # Then add the new message
            Add-Content $LOG_FILE -Value $msg

        } else {

            # Cache into a variable if the log isn't up yet
            $global:log_cache += $msg + "`n"
        }
    }
}


function Write-Header {
    param(
        [Parameter(Mandatory=$true, Position=1, HelpMessage="The message to write")]
        [string]$msg
    )
    $fill = "="*$msg.Length
    Output "====$fill===="
    Output "==  $msg  =="
    Output "====$fill===="
}


function Log-Err {
<#
.SYNOPSIS
Take a variable-length list of error variables and output them one by one. If
the firstArg=='fatal', then terminate the script if any of the error variables
is non-empty.

Parameters:
.PARAMETER firstArg
'fatal' or 'warn', to determine whether to terminate if any error variable is non-empty
.PARAMETER secondArg
 a string containing an overall description what theses errors are about.
.PARAMETER listArgs
one or more error variables
#>
    param(
        [Parameter(
            Mandatory=$true,
            Position=0
        )]
        [ValidateSet('fatal', 'warn')]
        [string]
        $firstArg = 'fatal',

        [Parameter(
            Mandatory=$true,
            Position=1
        )]
        [string]
        $secondArg,

        [Parameter(
            Mandatory=$false,
            ValueFromRemainingArguments=$true,
            Position=2
        )]
        [AllowEmptyString()]
        [string[]]
        $listArgs
    )
    # $listArgs cannot be empty, thus at least one error variable must be present
    $have_error = $false
    $err_count = 0
    $var_count = $listArgs.Length
    foreach ($listArg in $listArgs) {
        if ($listArg) {
            $have_error = $true
            $err_count = $err_count + 1
        }
    }

    # If all error variables are empty (no error occurred), we only log
    # and return.
    if (!$have_error) {
        $msg = "|STATUS| ${secondArg}: DONE"
        Output $msg
        return
    }

    # Falling through here means at least one error variable was non-empty,
    # and we log the details.
    $sep = "-"*79
    Output $sep
    $kind = $(If ($firstArg -eq 'fatal') {"ERROR"} Else {"WARNING"})
    $ending = $(If ($var_count -gt 1) {"s"} Else {""})
    Output "${kind}${ending} from ${secondArg}:"
    $count = 0
    foreach ($listArg in $listArgs) {
        Output $sep
        $err_str = $(If ($listArg) {$listArg} Else {"OK"})
        Output $('Err[{0}]: {1}' -f $count, $err_str)
        $count++
    }
    Output $sep

    if (($firstArg -eq 'fatal') -and $have_error) {
        Write-Notice-Logfile
        if ($UNATTENDED) { exit 1 }
        Read-Host "The program encountered a fatal error. Please check the logfile. Press Enter to close the console..."
        exit 1
    }
}


function Write-Notice-Logfile {

<#
.SYNOPSIS
    Write notice insode the logfile including an error message and also adding the log cache if necessary.
#>

    $msg = @"
AN ERROR OCCURED DURING THE INSTALLATION.

1. PLEASE CHECK that you are running the latest version of the Installer.
Link: https://github.com/ket-q/qiskit_windows_installer


2. PLEASE ALSO CHECK the SUPPORT/TROUBLESHOOTING section on our GitHub repository.
Link: https://github.com/ket-q/qiskit_windows_installer?tab=readme-ov-file#-faq--support--troubleshooting


We apologize for the possible inconvenience.
You will find the details of the installation process in this log file.
When sharing this log file with others please be aware that it contains certain private information such as your user ID.



"@

    if ($log_up) {
        # Read the beginning of the file (as many lines as $msg has)
        $linesToCheck = ($msg -split "`n").Count
        $currentTop = Get-Content $LOG_FILE -TotalCount $linesToCheck

        # Compare the top of the file with $msg
        if (($currentTop -join "`n").Trim() -ne $msg.Trim()) {
            $existingContent = Get-Content $LOG_FILE
            $msg | Set-Content $LOG_FILE
            $existingContent | Add-Content $LOG_FILE
        }
        Invoke-Native notepad $LOG_FILE
    } else {

            $downloadsPath = [System.IO.Path]::Combine($env:USERPROFILE, 'Downloads', 'log.txt')
            # Create and write to the new log file in Downloads
            $msg | Set-Content -Path $downloadsPath
            $global:log_cache | Add-Content -Path $downloadsPath
            Invoke-Native notepad $downloadsPath
        }
}


function Log-Status {
<#
.SYNOPSIS
Friendly, informative-character logging only (no error, no warnings).
Take a variable-length list of status variables and output them one by one.

Parameters:
(1) statusVars: one or more status variables of type string to output

#>
    param(
        [Parameter(
            Mandatory=$True,
            ValueFromRemainingArguments=$true,
            Position = 0
        )]
        [AllowEmptyString()]
        [string[]]
        $statusVars
    )

    foreach ($statusVar in $statusVars) {
       Output $statusVar
    }
}


function Check-Installation-Platform {
<#
.SYNOPSIS
Check whether the computer we're running on complies with the requirements
of this installer.
.DESCRIPTION
Conduct all possible up-front checks that ensure that the installation
will be possible on this computer:

1) platform is x86-64 (as our to-be-downloaded binary file names are
   currently hard-coded to the ABI version)
2) Windows version (v. 10 and 11 currently supported)
3) sufficient disk space (min 4GB of free space).
   FIXME: Because the space requirement will
   vary across Qiskit versions, a better space estimation method will
   be required in the future. Perhaps provide the required space in the
   requirements.txt file?
#>
    # CPU architecture


    try {

        if (($CPU_ARCHITECTURE -eq 'x86-64')) {
            Log-Status "x86-64 processor detected."

        } elseif (($CPU_ARCHITECTURE -eq 'x86')) {
            Log-Status "x86 processor detected."

        } elseif (($CPU_ARCHITECTURE -eq 'ARM64')) {
            Log-Status "ARM64 processor detected."
        } else {
            $err_msg = (
        "The installer currently only supports the 'x86-64', 'x86' and 'ARM64' architecture.",
        "Failed inside Check-Installation-Platform function"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg
    }

    } catch {
        $err_msg = (
            "Error while checking processor architecture",
            "Manual intervention required"
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }


    try {
        # Windows version
        $ver_prop = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
        $win_ver = (Get-ItemProperty $ver_prop).CurrentMajorVersionNumber
        if ( ($win_ver -ne 10) -and ($win_ver -ne 11) ) {
            $err_msg = (
                "The installer currently only supports Windows 10 and 11.",
                "But this computer is running Windows version $win_ver."
                ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg
            }
    } catch {
        $err_msg = (
            "Error while checking Windows version inside Check-Installation-Platform function",
            "Manual intervention required"
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }

    try {
        # Free disk space
        $req_space = 4GB
        $free_space = (Get-PSDrive 'C').Free
        if ( $free_space -lt $req_space ) {
            $req_rnd = [math]::Round($req_space/1GB, 1)
            $free_rnd = [math]::Round($free_space/1GB, 1)
            $err_msg = (
                "The installer requires a minimum of ${req_rnd} GB of free disk space",
                "on the C drive. But the C drive currently has only ${free_rnd} GB ",
                "available. Please make space on the C drive, and try again."
                ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg
            }
    } catch {
        $err_msg = (
            "Error while checking disk space inside Check-Installation-Platform function",
            "Manual intervention required"
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
}


function Refresh-PATH {
    # Reload PATH environment variable to get modifications from program installers
    Output "Refresh-Env old PATH: $env:Path"
    $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") +
              ";" +
              [System.Environment]::GetEnvironmentVariable("Path","User")
    Output "Refresh-Env new PATH: $env:Path"
}


function Refresh-pyenv_Env {
    # Reload PyEnv environment variable (except PATH) to get modifications from installer
    Output "Refresh-Env old PYENV: $env:PYENV"
    $env:PYENV = [System.Environment]::GetEnvironmentVariable("PYENV","Machine") +
               ";" +
               [System.Environment]::GetEnvironmentVariable("PYENV","User")
    Output "Refresh-Env new PYENV: $env:PYENV"

    #
    # PYENV_ROOT and PYENV_HOME seem to be unpopulated from pyenv-win installer
    #
    # Write-Host "Refresh-Env old PYENV_ROOT: $env:PYENV_ROOT"
    # $env:PYENV_ROOT = [System.Environment]::GetEnvironmentVariable("PYENV_ROOT","User")
    # Write-Host "Refresh-Env new PYENV_ROOT: $env:PYENV_ROOT"

    # Write-Host "Refresh-Env old PYENV_HOME: $env:PYENV_HOME"
    # $env:PYENV_HOME = [System.Environment]::GetEnvironmentVariable("PYENV_HOME","User")
    # Write-Host "Refresh-Env new PYENV_HOME: $env:PYENV_HOME"
}


function Invoke-Native {
<#
.SYNOPSIS
PoSH v. 5 does not automatically check the exit code of native commands.

Wrap passed native command to check its exit code and throw an exception
if non-zero.

The exit code is the only criterion for failure. When PoSH v. 5 captures the
stderr of a native command, each stderr line becomes an error record, and under
$ErrorActionPreference = 'Stop' the first one is a terminating error, even if
the command succeeds (exit code 0).The exception would be thrown on the call below, before
$LASTEXITCODE is checked. We therefore set $ErrorActionPreference to 'Continue'
inside this function (the assignment is local to the function): stderr output is
printed, and a command that fails is still detected by its non-zero exit code.

stderr is merged into the pipeline (2>&1) so that each stderr line, which
arrives as an ErrorRecord, can be written to the console and the log via
Output. stdout lines are passed through unchanged, so callers can still
capture the command's output.

Use this function for native commands only. PowerShell scripts signal failure
through PowerShell errors, not exit codes, and must run under 'Stop'.

Parameters:
(1) command: the native command to run
(2) command arguments: possibly empty list of arguments (usually strings)

#>

    param(
        [Parameter(Mandatory = $true)]
        [string] $Command,

        [Parameter(Mandatory = $false)]
        [string[]] $Arguments = @()
    )

    $ErrorActionPreference = 'Continue'

    $global:LASTEXITCODE = 0

    & $Command @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            Output "STDERR: $($_.ToString())"
        } else {
            $_
        }
    }
    $err = $global:LASTEXITCODE

    if ($err -ne 0) {
        throw "Native command '$Command $Arguments' returned $err"
    }
}


function Download-File {
    param(
        [Parameter(
            Mandatory=$true,
            Position=0
        )]
        [string]
        $source_URL,

        [Parameter(
            Mandatory=$true,
            Position=1
        )]
        [string]
        $target_name
    )

    Log-Status "Downloading $source_URL..."

    try {
        Invoke-Native -Command 'curl.exe' -Arguments @('--noproxy', '*', '--silent', '-L', '-o', $target_name, $source_URL)
    }
    catch {
        $err_msg = (
            "File download from $source_URL failed in Download-File function",
            "Manual check required."
            ) -join "rn"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }

    Log-Status 'Download DONE.'

}


enum MVCRStatus {
    NotInstalled = 0
    Outdated = 1
    UpToDate = 2
}

# Function to check if VC++ Redistributable is installed
function Check-MVCR {

    # Define both 64-bit (Native) and 32-bit (Wow6432Node) registry paths
    $RegistryPaths = @(
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )

    $RequiredRedistributables = @()
    
    switch ($CPU_ARCHITECTURE) {
        "ARM64" {
            $RequiredRedistributables = @(
                "Microsoft Visual C++ 2015-2022 Redistributable (x86)*",
                "Microsoft Visual C++ 2015-2022 Redistributable (x64)*",
                "Microsoft Visual C++ 2022 Redistributable (Arm64)*"
            )
        }
        "x86-64" {
            $RequiredRedistributables = @(
                "Microsoft Visual C++ 2015-2022 Redistributable (x86)*",
                "Microsoft Visual C++ 2015-2022 Redistributable (x64)*"
            )
        }
        "x86" {
            $RequiredRedistributables = @(
                "Microsoft Visual C++ 2015-2022 Redistributable (x86)*"
            )
        }
        default {
            return [MVCRStatus]::NotInstalled
        }
    }

    $AtLeastOneOutdated = $false

    foreach ($redistributable in $RequiredRedistributables) {
        $entry = $null
        
        # Search across all defined registry hives
        foreach ($path in $RegistryPaths) {
            $entry = Get-ItemProperty $path -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -like $redistributable } |
                Select-Object -First 1

            if ($entry) {
                break # Exit the inner loop once the redistributable is found
            }
        }

        # If it wasn't found in ANY registry path, it is missing
        if (-not $entry) {
            return [MVCRStatus]::NotInstalled
        }
        
        Log-Status "Found: $($entry.DisplayName)"

        # Ensure DisplayVersion exists before casting to avoid [System.Version] parsing errors
        if ([string]::IsNullOrWhiteSpace($entry.DisplayVersion)) {
            Log-Status "Warning: DisplayVersion is null or empty for $($entry.DisplayName)."
            $AtLeastOneOutdated = $true
            continue
        }

        try {
            $InstalledVersion = [System.Version]$entry.DisplayVersion
            if ($InstalledVersion -lt [System.Version]$MVCR_min_version) {
                $AtLeastOneOutdated = $true
            }
        }
        catch {
            Log-Status "Error parsing version string '$($entry.DisplayVersion)' for $($entry.DisplayName)."
            $AtLeastOneOutdated = $true
        }
    }

    if ($AtLeastOneOutdated) {
        return [MVCRStatus]::Outdated
    }

    return [MVCRStatus]::UpToDate
}



# Function to uninstall all installed VC++ Redistributables
function Uninstall-MVCR {
    $UninstallKeys = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall",
                    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"

    $InstalledProducts = Get-ChildItem -Path $UninstallKeys | ForEach-Object {
        $Product = Get-ItemProperty -Path $_.PsPath
        if ($Product.DisplayName -match "Microsoft Visual C\+\+.*Redistributable") {
            return $Product
        }
    }

    foreach ($Product in $InstalledProducts) {
        if ($Product -and $Product.UninstallString) {
            Log-Status "Uninstalling: $($Product.DisplayName)"
            Start-Process -FilePath "msiexec.exe" -ArgumentList "/x $($Product.PSChildName) /quiet /norestart" -Wait
        }
    }
}


function Install-MVCR {
    function Install-MVCR-Version($arch, $url) {
        $installerPath = Join-Path $env:TEMP (Split-Path $url -Leaf)

        Log-Status "Downloading Microsoft Visual C++ Redistributable $arch installer."
        try {
            Download-File $url $installerPath
        } catch {
            $err_msg = "Download file of MVCR $arch failed`r`nManual check required"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
            return
        }

        try {
            # Added /install switch explicitly for Burn engine bootstrappers
            $process = Start-Process -FilePath $installerPath -ArgumentList "/install /quiet /norestart" -Verb RunAs -PassThru -Wait
        } catch {
            $err_msg = "Execution of MVCR $arch installer failed`r`nManual check required"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
            return
        }

        # Evaluate MSI/Bootstrapper Exit Codes
        switch ($process.ExitCode) {
            0 {
                Log-Status "MVCR $arch installed successfully."
            }
            1638 {
                Log-Status "MVCR $arch is already installed or a newer version exists (Exit Code 1638). Bypassing."
            }
            3010 {
                Log-Status "MVCR $arch installed successfully, but a reboot is required (Exit Code 3010)."
            }
            1641 {
                Log-Status "MVCR $arch installed successfully. Reboot initiated by installer (Exit Code 1641)."
            }
            default {
                $err_msg = "Error during MVCR $arch installation`r`nManual check required"
                Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs "Code Error: $($process.ExitCode)"
            }
        }

        try {
            if (Test-Path $installerPath) {
                Remove-Item -Path $installerPath -Force
            }
        } catch {
            $err_msg = "Couldn't remove MVCR $arch installer`r`nManual check required"
            Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
    }

    Install-MVCR-Version 'x86' "https://aka.ms/vs/17/release/vc_redist.x86.exe"

    if ($CPU_ARCHITECTURE -eq 'ARM64' -or $CPU_ARCHITECTURE -eq 'x86-64') {
        Install-MVCR-Version 'x86-64' "https://aka.ms/vs/17/release/vc_redist.x64.exe"
    }

    if ($CPU_ARCHITECTURE -eq 'ARM64') {
        Install-MVCR-Version 'ARM64' "https://aka.ms/vs/17/release/vc_redist.arm64.exe"
    }
}



function Install-VSCode {
    # Determine installer URL based on architecture
    switch ($CPU_ARCHITECTURE) {
        'x86'   { $VSCode_URL = 'https://code.visualstudio.com/sha/download?build=stable&os=win32-user' }
        'x86-64' { $VSCode_URL = 'https://code.visualstudio.com/sha/download?build=stable&os=win32-x64-user' }
        'ARM64' { $VSCode_URL = 'https://code.visualstudio.com/sha/download?build=stable&os=win32-arm64-user' }
        default {
            $err_msg = "Unsupported CPU architecture '$CPU_ARCHITECTURE' for VSCode installation."
            Log-Err -firstArg 'fatal' -secondArg $err_msg
            return
        }
    }

    $VSCode_installer = 'vscode_installer.exe'
    $VSCode_installer_path = Join-Path ${env:TEMP} -ChildPath $VSCode_installer

    # Download VSCode
    Log-Status "Downloading VSCode installer for $CPU_ARCHITECTURE."

    try {
        Download-File $VSCode_URL $VSCode_installer_path
    } catch {
        $err_msg = (
            "Download of VS Code inside the Install-VSCode function failed",
            "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

    # Log what we got, so a failing launch can be told apart from a bad download
    $size = (Get-Item $VSCode_installer_path).Length
    $sig = (Get-AuthenticodeSignature $VSCode_installer_path).Status
    Log-Status "VSCode installer: $size bytes, signature $sig."

    # Install VSCode
    Log-Status 'Running VSCode installer.'
    $unattended_args = '/VERYSILENT /MERGETASKS=desktopicon,addtopath,!runcode'

    try {
        Start-Process -FilePath $VSCode_installer_path -ArgumentList $unattended_args -Wait -Passthru
    } catch {
        $err_msg = (
            "Installation of VSCode inside the Install-VSCode function failed",
            "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

    try {
        Remove-Item $VSCode_installer_path
    } catch {
        $err_msg = (
            "Cleanup of VSCode installer path failed inside Install-VSCode function",
            "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

    Log-Status 'VSCode installation DONE.'
}


function Install-VSCode-Extension {
    param (
        [Parameter(
            Mandatory = $true,
            Position = 1,
            HelpMessage = 'Name of VSCode extension to install')]
        [string]$ext
    )

    try {
        $installed = Invoke-Native -Command $CODE_CMD -Arguments @('--list-extensions')
        if ( @($installed | Where-Object { $_ -match $ext }).Count -ge 1 ) {
            Log-Status "VSCode extension $ext already installed"
            return
        }
    } catch {
        $err_msg = (
            "VS Code extension check failed inside Install-VSCode-Extension function",
            "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)

    }


    try {
        Invoke-Native -Command $CODE_CMD -Arguments @('--install-extension', $ext)
    }
    catch {
        $err_msg = (
            "VS Code extension $ext failed inside Install-VSCode-Extension function",
            "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
}


function Install-pyenv-win {

    Log-Status 'Downloading pyenv-win.'

    $pyenv_installer = 'install_pyenv_win.ps1'
    $pyenv_installer_path = Join-Path ${env:TEMP} -ChildPath $pyenv_installer
    $pyenv_win_URL = 'https://raw.githubusercontent.com/pyenv-win/pyenv-win/master/pyenv-win/install-pyenv-win.ps1'

    try {
        Download-File $pyenv_win_URL $pyenv_installer_path
    } catch {
        $err_msg = (
            "Download-call error inside the Install-pyenv-win function",
            'Manual check required.'
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }

    $pyvenv_test_path = Join-Path ${env:USERPROFILE} -ChildPath '.pyenv'


    if ((Test-Path $pyvenv_test_path)) {
        try {
            Remove-Item -Recurse -Force $pyvenv_test_path
        } catch {
            $err_msg = (
                "Error removing $pyvenv_test_path inside the Install-pyenv-win function",
                'Manual check required.'
                ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
            }
    }



    Log-Status 'Installing pyenv-win.'
    try {
        & "${pyenv_installer_path}"
    }
    catch {
        $err_msg = (
                "./{pyenv_installer} failed inside the Install-pyenv-win function",
                'Manual check required.'
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

    # Cleanup
    try {
        Remove-Item $pyenv_installer_path
    } catch {
        $err_msg = (
                "Error removing $pyenv_installer_path inside the Install-pyenv-win function",
                'Manual check required.'
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
    Log-Status 'DONE.'
}


function Check-pyenv-List {
    param (
        [Parameter(
            Mandatory = $true,
            Position = 1,
            HelpMessage = "Python version to look for in pyenv local list")]
        [string]$ver
    )
    try {
        $versions = Invoke-Native -Command $PYENV_EXE -Arguments @('install', '-l')
    }
    catch {
        $err_msg = (
                'pyenv install -l failed inside Check-pyenv-List function',
                'Manual check required.'
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
    # For the regexp match, the dots in the version string are meta-chars
    # that we need to escape:
    $version_pattern = [regex]::Escape($ver)

    # \b means we only match on word boundaries.
    if ( !($versions -match "\b${version_pattern}\b") ) {
        Log-Status "pyenv does not list Python version '$ver'."
        return $false
    }
    Log-Status "pyenv supports Python version $ver."
    return $true
}


function Lookup-pyenv-Cache {
<#
.SYNOPSIS
Consult the pyenv local list of supported Python versions whether $ver is provided.
If not, determine whether our local pyenv list should be updated and re-check
after the update.

We generally try to avoid updating the local pyenv list because it is slow.
The only time we ever consider updating is when the thought-after Python version
in $ver does not show up in our local list. At that point we consider updating
the cache, but only if the last check is older than 12h.

Parameters:
    $ver: the version of Python we're looking for.

Return value:
    $true: if $ver can be provided by pyenv
    $false: otherwise
#>
    param (
        [Parameter(
            Mandatory = $true,
            Position = 1,
            HelpMessage = "Python version to look for in pyenv local list")]
        [string]$ver,

        [Parameter(
            Mandatory = $true,
            Position = 2,
            HelpMessage = "Path to the installer root folder")]
        [string]$ROOT_DIR
    )

    if ( (Check-pyenv-List $ver) ) {
        # Python $ver is supported
        return $true
    }

    # If we fall through here, then pyenv's local list of supported Python
    # versions does not contain $ver.

    $stamp = Join-Path $ROOT_DIR -ChildPath 'stamp.txt' # timestamp file
    $format = "yyyy-MM-dd_HH:mm:ss"  # timestamp format

    $need_refresh = $false  # Will be set to $true if pyenv cache is outdated
    $now = Get-Date

    if (!(Test-Path $stamp)) {
        # $stamp file does not exist, we never refreshed the cache
        $need_refresh = $true
    } else {
        # $stamp exists, determine whether the last check is past long enough
        # to warrant re-checking.
        $found = switch -File $stamp -RegEx {
            '^\d\d\d\d-\d\d-\d\d_\d\d:\d\d:\d\d$' {
                $timestamp = $matches[0]
                $true
                break }
            }
        if ( !$found ) {
            # $stamp does not contain a valid timestamp -> error out

            $err_msg = (
                'reading out timestamp of last pyenv cache update',
                'The timestamp file is corrupted.',
                "Path: $stamp"
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg

        }
        # If we fall through here we have date/time of last check in $timestamp
        $last_checked = [datetime]::ParseExact($timestamp, $format, $null)
        $hours_since_last_check = ($now - $last_checked).TotalHours

        if ($hours_since_last_check -gt 12) {
            $need_refresh = $true
        }
    }

    if ( !$need_refresh ) {
        # A cache update was not necessary. Thus
        # there's no point in another lookup and we give up.
        Log-Status "pywin cache already updated within the last 12 hours."
        Log-Status "No further update was attempted."
        return $false
    }

    # If we fall through here, the cache update and re-lookup is required
    Log-Status "Your pywin cache was not updated within the last 12 hours."
    Log-Status "Updating now, which may take some time..."
    try {
        Invoke-Native -Command $PYENV_EXE -Arguments @('update')
    }
    catch {
        $err_msg = (
                "pyenv update failed inside the Lookup-pyenv-Cache function",
                'Manual check required'
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
    # Update $stamp with new timestamp
    $now.ToString($format) | Out-File -FilePath $stamp

    # Cache update succeeded, test one more time and return result
    return Check-pyenv-List $ver
}


function Test-symeng-Module {
<#
.SYNOPSIS
Import the symengine Python module from the Python interpreter. The symengine
module is a Python wrapper for a machine-code library and thus error-prone for
installation failures.
#>
    Log-Status 'Testing the symengine Python module.'
    try {
        Invoke-Native -Command $VENV_PYTHON -Arguments @('-c', 'import symengine')
        Log-Status 'PASSED.'
    }
    catch {
        $err_msg = (
                "Symengine module test",
                'Manual check required'
                ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
}


function Test-qiskit-version {
<#
.SYNOPSIS
Import the qiskit version number, and compare it to the expected version.
#>
    Log-Status 'Testing installed Qiskit version number.'

    try {
        $py_cmd = 'from qiskit import __version__; print(__version__)'
        $v = Invoke-Native -Command $VENV_PYTHON -Arguments @('-c', $py_cmd)
    }
    catch {
        $err_msg = (
                "Qiskit version test failed"
                ) -join "`r`n"
        Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

    if ( $v -eq $qiskit_version ) {
        Log-Status "Detected Qiskit version number $v."
    } else {
        $err_msg = (
                "Qiskit version number check failed"
                ) -join "`r`n"
        Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
}


function Get-Pinned-Qiskit-Version {
<#
.SYNOPSIS
Return the Qiskit version pinned in a requirements file (e.g. '2.5.2' for
'qiskit[visualization]==2.5.2'), or $null when the file has no exact pin.
Other packages such as qiskit-aer are not matched.
#>
    param (
        [Parameter(
            Mandatory = $true,
            Position = 1)]
        [string]$requirements_path
    )

    foreach ($line in Get-Content -LiteralPath $requirements_path) {
        $line = ($line -replace '#.*$', '').Trim()
        if ($line -match '^qiskit(\[[^\]]*\])?\s*==\s*(\d+(\.\d+)*)\s*(;.*)?$') {
            return $Matches[2]
        }
    }
    return $null
}


function Setup-Qiskit {

    param (
        [Parameter(
            Mandatory = $true,
            Position = 1)]
        [string]$qiskit_output,

        # Full path of a custom requirements file, if the user selected one
        [string]$custom_requirements
    )
    $qiskit_output = $qiskit_output -replace '\s*\(latest\)$', ''

    $qiskit_version = $qiskit_output.Replace("qiskit_", "")

    # Name of venv in .virtualenvs
    $qwi_vstr = 'qiskit_' + $qiskit_version.Replace('.', '_')

    if ($custom_requirements) {
        # A separate venv, so that a custom install does not overwrite the
        # official install of the same Qiskit version
        $qwi_vstr += '_custom'
    }

    $requirements_file = 'requirements_'+ $qwi_vstr +'.txt'
    #$requirements_file = "symeng_requirements.txt"

    if ($custom_requirements) {
        # Copied instead of downloaded in Step 10
        $req_URL = $null
        Log-Status "Selected Qiskit $qiskit_version (custom requirements file: $custom_requirements)."
    } else {
        $req_URL = "${CONFIG_URL}/${requirements_file}"
        Log-Status "Selected Qiskit $qiskit_version (requirements file: $requirements_file)."
    }

    return $qiskit_version, $qwi_vstr, $requirements_file, $req_URL
}


# ===============================================
# ================ CONFIG WINDOW ================
# ===============================================

function Config-window{
    Add-Type -AssemblyName PresentationFramework

    # Layout and styles of the window. The license rows and the Qiskit versions
    # are filled in from code below.
    # Keep this markup ASCII-only and write other characters as XML character
    # references (&#x...;): Windows PowerShell 5.1 reads this file as ANSI.
    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Qiskit Installer for Windows"
        Width="820" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" ResizeMode="CanMinimize"
        Background="#161616" Foreground="#F4F4F4"
        FontFamily="Segoe UI" FontSize="14" UseLayoutRounding="True">
    <Window.Resources>
        <SolidColorBrush x:Key="SurfaceBrush" Color="#262626"/>
        <SolidColorBrush x:Key="SurfaceBorderBrush" Color="#393939"/>
        <SolidColorBrush x:Key="FieldBrush" Color="#393939"/>
        <SolidColorBrush x:Key="HoverBrush" Color="#4C4C4C"/>
        <SolidColorBrush x:Key="LineBrush" Color="#6F6F6F"/>
        <SolidColorBrush x:Key="TextBrush" Color="#F4F4F4"/>
        <SolidColorBrush x:Key="MutedTextBrush" Color="#C6C6C6"/>
        <SolidColorBrush x:Key="SubtleTextBrush" Color="#8D8D8D"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#0F62FE"/>
        <SolidColorBrush x:Key="AccentHoverBrush" Color="#0050E6"/>
        <SolidColorBrush x:Key="AccentPressedBrush" Color="#002D9C"/>
        <SolidColorBrush x:Key="FocusBrush" Color="#4589FF"/>
        <SolidColorBrush x:Key="LinkBrush" Color="#78A9FF"/>
        <SolidColorBrush x:Key="LinkHoverBrush" Color="#A6C8FF"/>

        <Style x:Key="Card" TargetType="Border">
            <Setter Property="Background" Value="{StaticResource SurfaceBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource SurfaceBorderBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="8"/>
            <Setter Property="Padding" Value="24,20"/>
            <Setter Property="Margin" Value="0,0,0,16"/>
        </Style>

        <Style x:Key="SectionTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="18"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Margin" Value="0,0,0,6"/>
        </Style>

        <Style x:Key="SectionText" TargetType="TextBlock">
            <Setter Property="Foreground" Value="{StaticResource MutedTextBrush}"/>
            <Setter Property="TextWrapping" Value="Wrap"/>
            <Setter Property="Margin" Value="0,0,0,12"/>
        </Style>

        <!-- One row of the license list. The negative margin lines the
             checkbox up with the card text while the hover background
             reaches into the card padding. -->
        <Style x:Key="LicenseRow" TargetType="Border">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="Padding" Value="10,9"/>
            <Setter Property="Margin" Value="-10,0"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Background" Value="#333333"/>
                </Trigger>
            </Style.Triggers>
        </Style>

        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="{StaticResource TextBrush}"/>
            <Setter Property="FontSize" Value="15"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="CheckBox">
                        <Grid Background="Transparent">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <Grid Width="20" Height="20" VerticalAlignment="Center">
                                <Border x:Name="FocusRing" Margin="-4" CornerRadius="7" BorderThickness="2"
                                        BorderBrush="{StaticResource FocusBrush}" Visibility="Hidden"/>
                                <Border x:Name="Box" CornerRadius="4" BorderThickness="2"
                                        BorderBrush="{StaticResource SubtleTextBrush}" Background="Transparent">
                                    <Path x:Name="Mark" Data="M 3,8 L 6.5,11.5 L 13,4.5" Stroke="White"
                                          StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                                          StrokeLineJoin="Round" Visibility="Hidden"/>
                                </Border>
                            </Grid>
                            <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center"
                                              RecognizesAccessKey="True"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Box" Property="BorderBrush" Value="{StaticResource TextBrush}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                                <Setter TargetName="Box" Property="Background" Value="{StaticResource AccentBrush}"/>
                                <Setter TargetName="Box" Property="BorderBrush" Value="{StaticResource AccentBrush}"/>
                                <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <MultiTrigger>
                                <MultiTrigger.Conditions>
                                    <Condition Property="IsChecked" Value="True"/>
                                    <Condition Property="IsMouseOver" Value="True"/>
                                </MultiTrigger.Conditions>
                                <Setter TargetName="Box" Property="Background" Value="{StaticResource AccentHoverBrush}"/>
                                <Setter TargetName="Box" Property="BorderBrush" Value="{StaticResource AccentHoverBrush}"/>
                            </MultiTrigger>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="FocusRing" Property="Visibility" Value="Visible"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="Hyperlink">
            <Setter Property="Foreground" Value="{StaticResource LinkBrush}"/>
            <Setter Property="TextDecorations" Value="{x:Null}"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Foreground" Value="{StaticResource LinkHoverBrush}"/>
                    <Setter Property="TextDecorations" Value="Underline"/>
                </Trigger>
            </Style.Triggers>
        </Style>

        <!-- Outlined button, used for Cancel and for secondary actions -->
        <Style x:Key="SecondaryButton" TargetType="Button">
            <Setter Property="Foreground" Value="{StaticResource TextBrush}"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="BorderBrush" Value="{StaticResource LineBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="20,0"/>
            <Setter Property="Height" Value="40"/>
            <Setter Property="MinWidth" Value="120"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border x:Name="FocusRing" Margin="-4" CornerRadius="9" BorderThickness="2"
                                    BorderBrush="{StaticResource FocusBrush}" Visibility="Hidden"/>
                            <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6"
                                    Padding="{TemplateBinding Padding}">
                                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                                  RecognizesAccessKey="True"/>
                            </Border>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="FocusRing" Property="Visibility" Value="Visible"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Background" Value="{StaticResource FieldBrush}"/>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Setter Property="Background" Value="{StaticResource HoverBrush}"/>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter Property="Foreground" Value="{StaticResource SubtleTextBrush}"/>
                    <Setter Property="BorderBrush" Value="{StaticResource SurfaceBorderBrush}"/>
                </Trigger>
            </Style.Triggers>
        </Style>

        <!-- Filled button for the main action of the window -->
        <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource SecondaryButton}">
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="Background" Value="{StaticResource AccentBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource AccentBrush}"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True">
                    <Setter Property="Background" Value="{StaticResource AccentHoverBrush}"/>
                    <Setter Property="BorderBrush" Value="{StaticResource AccentHoverBrush}"/>
                </Trigger>
                <Trigger Property="IsPressed" Value="True">
                    <Setter Property="Background" Value="{StaticResource AccentPressedBrush}"/>
                    <Setter Property="BorderBrush" Value="{StaticResource AccentPressedBrush}"/>
                </Trigger>
                <Trigger Property="IsEnabled" Value="False">
                    <Setter Property="Foreground" Value="{StaticResource SubtleTextBrush}"/>
                    <Setter Property="Background" Value="{StaticResource FieldBrush}"/>
                    <Setter Property="BorderBrush" Value="{StaticResource FieldBrush}"/>
                    <Setter Property="Cursor" Value="Arrow"/>
                </Trigger>
            </Style.Triggers>
        </Style>

        <!-- The whole ComboBox field opens the drop-down; this toggle only catches the clicks -->
        <ControlTemplate x:Key="ComboBoxToggle" TargetType="ToggleButton">
            <Border Background="Transparent"/>
        </ControlTemplate>

        <Style TargetType="ComboBox">
            <Setter Property="Foreground" Value="{StaticResource TextBrush}"/>
            <Setter Property="FontSize" Value="15"/>
            <Setter Property="Height" Value="40"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBox">
                        <Grid>
                            <Border x:Name="Field" Background="{StaticResource FieldBrush}"
                                    BorderBrush="{StaticResource LineBrush}" BorderThickness="1" CornerRadius="6"/>
                            <ContentPresenter Margin="14,0,40,0" VerticalAlignment="Center" IsHitTestVisible="False"
                                              Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"/>
                            <TextBlock x:Name="Placeholder" Margin="14,0,40,0" VerticalAlignment="Center"
                                       IsHitTestVisible="False" Text="Select a version"
                                       Foreground="{StaticResource SubtleTextBrush}" Visibility="Hidden"/>
                            <Path x:Name="Arrow" Margin="0,0,16,0" HorizontalAlignment="Right" VerticalAlignment="Center"
                                  Data="M 0,0 L 5,5 L 10,0" Stroke="{StaticResource MutedTextBrush}"
                                  StrokeThickness="1.5" IsHitTestVisible="False"/>
                            <ToggleButton Template="{StaticResource ComboBoxToggle}" Focusable="False" ClickMode="Press"
                                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
                            <Popup x:Name="PART_Popup" Placement="Bottom" VerticalOffset="4" AllowsTransparency="True"
                                   Focusable="False" PopupAnimation="Fade"
                                   IsOpen="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                                <!-- Margin leaves room for the shadow -->
                                <Grid Margin="0,0,10,10"
                                      MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}"
                                      MaxHeight="{TemplateBinding MaxDropDownHeight}">
                                    <Border Background="#333333" CornerRadius="6">
                                        <Border.Effect>
                                            <DropShadowEffect BlurRadius="14" ShadowDepth="3" Opacity="0.6"/>
                                        </Border.Effect>
                                    </Border>
                                    <Border BorderBrush="{StaticResource LineBrush}" BorderThickness="1"
                                            CornerRadius="6" Padding="4">
                                        <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                                            <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Contained"/>
                                        </ScrollViewer>
                                    </Border>
                                </Grid>
                            </Popup>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="SelectedItem" Value="{x:Null}">
                                <Setter TargetName="Placeholder" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Field" Property="Background" Value="{StaticResource HoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsKeyboardFocusWithin" Value="True">
                                <Setter TargetName="Field" Property="BorderBrush" Value="{StaticResource FocusBrush}"/>
                            </Trigger>
                            <Trigger Property="IsDropDownOpen" Value="True">
                                <Setter TargetName="Field" Property="BorderBrush" Value="{StaticResource FocusBrush}"/>
                                <Setter TargetName="Arrow" Property="Data" Value="M 0,5 L 5,0 L 10,5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="ComboBoxItem">
            <Setter Property="Foreground" Value="{StaticResource TextBrush}"/>
            <Setter Property="FontSize" Value="15"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ComboBoxItem">
                        <Border x:Name="Item" Background="Transparent" CornerRadius="4" Padding="10,8">
                            <ContentPresenter/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsHighlighted" Value="True">
                                <Setter TargetName="Item" Property="Background" Value="{StaticResource HoverBrush}"/>
                            </Trigger>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="Item" Property="Background" Value="{StaticResource AccentBrush}"/>
                            </Trigger>
                            <MultiTrigger>
                                <MultiTrigger.Conditions>
                                    <Condition Property="IsSelected" Value="True"/>
                                    <Condition Property="IsHighlighted" Value="True"/>
                                </MultiTrigger.Conditions>
                                <Setter TargetName="Item" Property="Background" Value="{StaticResource AccentHoverBrush}"/>
                            </MultiTrigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- Slim scroll bar that matches the dark theme -->
        <Style TargetType="ScrollBar">
            <Setter Property="Width" Value="10"/>
            <Setter Property="MinWidth" Value="10"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="ScrollBar">
                        <Track x:Name="PART_Track" IsDirectionReversed="True">
                            <Track.Thumb>
                                <Thumb>
                                    <Thumb.Template>
                                        <ControlTemplate TargetType="Thumb">
                                            <Border Background="{StaticResource LineBrush}" CornerRadius="3" Margin="2"/>
                                        </ControlTemplate>
                                    </Thumb.Template>
                                </Thumb>
                            </Track.Thumb>
                        </Track>
                        <ControlTemplate.Triggers>
                            <Trigger Property="Orientation" Value="Horizontal">
                                <Setter TargetName="PART_Track" Property="IsDirectionReversed" Value="False"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Width" Value="Auto"/>
                    <Setter Property="MinWidth" Value="0"/>
                    <Setter Property="Height" Value="10"/>
                    <Setter Property="MinHeight" Value="10"/>
                </Trigger>
            </Style.Triggers>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <ScrollViewer x:Name="ContentScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel Margin="32,24,32,8">
                <!-- The 800x350 logo picture has wide transparent margins: show it at 70%
                     scale and crop to the lettering (y 100 to 200 in the original picture) -->
                <Grid Height="76" ClipToBounds="True">
                    <Image Width="560" Height="245" VerticalAlignment="Top" Margin="-14,-67,0,0"
                           Source="https://github.com/ket-q/qiskit_windows_installer/blob/main/resources/assets/QIWI_logo_white.png?raw=true"/>
                </Grid>
                <TextBlock x:Name="VersionText" HorizontalAlignment="Center" Margin="0,8,0,24"
                           FontSize="12" Foreground="{StaticResource SubtleTextBrush}"/>

                <!-- Two pages in the same place. The main page is hidden rather than
                     collapsed, so that the window keeps its size when switching. -->
                <Grid>
                    <StackPanel x:Name="MainPage">
                        <Border Style="{StaticResource Card}">
                            <StackPanel>
                                <TextBlock Style="{StaticResource SectionTitle}" Text="License agreements"/>
                                <TextBlock Style="{StaticResource SectionText}">
                                    The Qiskit Installer for Windows will install the following software packages on your
                                    computer. By checking each box and continuing,
                                    <Run FontWeight="SemiBold" Foreground="{StaticResource TextBrush}">you agree to respect the following license agreements:</Run>
                                </TextBlock>
                                <StackPanel x:Name="LicenseList"/>
                            </StackPanel>
                        </Border>

                        <Border Style="{StaticResource Card}">
                            <StackPanel>
                                <TextBlock Style="{StaticResource SectionTitle}" Text="Qiskit version"/>
                                <TextBlock Style="{StaticResource SectionText}" Text="Select the Qiskit version you wish to install."/>
                                <DockPanel>
                                    <ComboBox x:Name="VersionComboBox" DockPanel.Dock="Left" Width="260"/>
                                    <TextBlock x:Name="CustomRequirementsInfo" Margin="16,0,0,0" TextWrapping="Wrap"
                                               VerticalAlignment="Center" Foreground="{StaticResource MutedTextBrush}"
                                               Visibility="Collapsed"/>
                                </DockPanel>
                            </StackPanel>
                        </Border>

                        <Button x:Name="AdvancedButton" Style="{StaticResource SecondaryButton}"
                                HorizontalAlignment="Left" Margin="0,0,0,16">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="Advanced setup" VerticalAlignment="Center"/>
                                <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="10" Text="&#xE76C;"
                                           VerticalAlignment="Center" Margin="10,2,0,0"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>

                    <StackPanel x:Name="AdvancedPage" Visibility="Collapsed">
                        <Border Style="{StaticResource Card}">
                            <StackPanel>
                                <TextBlock Style="{StaticResource SectionTitle}" Text="Custom requirements file"/>
                                <TextBlock Style="{StaticResource SectionText}"
                                           Text="Install the packages listed in your own requirements file instead of a version from the list."/>
                                <DockPanel LastChildFill="False">
                                    <Button x:Name="CustomRequirementsButton" DockPanel.Dock="Left"
                                            Style="{StaticResource SecondaryButton}">
                                        <StackPanel Orientation="Horizontal">
                                            <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="16" Text="&#xED25;"
                                                       VerticalAlignment="Center" Margin="0,0,10,0"/>
                                            <TextBlock x:Name="CustomRequirementsText" Text="Select custom requirements file&#x2026;"
                                                       VerticalAlignment="Center" MaxWidth="240" TextTrimming="CharacterEllipsis"/>
                                        </StackPanel>
                                    </Button>
                                    <!-- Shown once a custom file is selected, to go back to the version list -->
                                    <Button x:Name="ClearCustomRequirementsButton" DockPanel.Dock="Left"
                                            Style="{StaticResource SecondaryButton}" MinWidth="40" Padding="0" Width="40"
                                            Margin="8,0,0,0" Visibility="Collapsed" ToolTip="Clear custom requirements file">
                                        <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="12" Text="&#xE711;"/>
                                    </Button>
                                </DockPanel>
                                <TextBlock Style="{StaticResource SectionTitle}" Text="Setup notebook" Margin="0,20,0,6"/>
                                <Border Style="{StaticResource LicenseRow}">
                                    <CheckBox x:Name="OpenNotebookCheckBox" IsChecked="True" FontSize="14">
                                        <TextBlock TextWrapping="Wrap"
                                                   Text="Open VS Code with the IBM Quantum account setup notebook after installation"/>
                                    </CheckBox>
                                </Border>
                            </StackPanel>
                        </Border>

                        <Button x:Name="BackButton" Style="{StaticResource SecondaryButton}"
                                HorizontalAlignment="Left" Margin="0,0,0,16">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock FontFamily="Segoe MDL2 Assets" FontSize="10" Text="&#xE76B;"
                                           VerticalAlignment="Center" Margin="0,2,10,0"/>
                                <TextBlock Text="Back" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </StackPanel>
                </Grid>
            </StackPanel>
        </ScrollViewer>

        <!-- The buttons stay visible when the content above has to scroll -->
        <Border Grid.Row="1" BorderBrush="{StaticResource SurfaceBorderBrush}" BorderThickness="0,1,0,0" Padding="32,16">
            <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                    <Button x:Name="CancelButton" Content="Cancel" Style="{StaticResource SecondaryButton}"
                            IsCancel="True" Margin="0,0,12,0"/>
                    <Button x:Name="ContinueButton" Content="Continue" Style="{StaticResource PrimaryButton}"
                            IsEnabled="False"/>
                </StackPanel>
                <TextBlock x:Name="HintText" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,16,0"
                           Foreground="{StaticResource SubtleTextBrush}"/>
            </DockPanel>
        </Border>
    </Grid>
</Window>
'@

    $window = [Windows.Markup.XamlReader]::Parse($xaml)

    $licenseList = $window.FindName('LicenseList')
    $comboBox = $window.FindName('VersionComboBox')
    $buttonCustomRequirements = $window.FindName('CustomRequirementsButton')
    $buttonClearCustomRequirements = $window.FindName('ClearCustomRequirementsButton')
    $customRequirementsText = $window.FindName('CustomRequirementsText')
    $customRequirementsInfo = $window.FindName('CustomRequirementsInfo')
    $checkBoxOpenNotebook = $window.FindName('OpenNotebookCheckBox')
    $buttonAdvanced = $window.FindName('AdvancedButton')
    $buttonBack = $window.FindName('BackButton')
    $mainPage = $window.FindName('MainPage')
    $advancedPage = $window.FindName('AdvancedPage')
    $contentScroll = $window.FindName('ContentScroll')
    $buttonProceed = $window.FindName('ContinueButton')
    $buttonCancel = $window.FindName('CancelButton')
    $hintText = $window.FindName('HintText')

    $window.FindName('VersionText').Text = "Version $QISKIT_WINDOWS_INSTALLER_VERSION"

    # The window grows with its content, but not beyond the screen. Past that,
    # the content scrolls and the buttons at the bottom stay in view.
    $window.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height

    $buttonAdvanced.Add_Click({
        $mainPage.Visibility = [System.Windows.Visibility]::Hidden
        $advancedPage.Visibility = [System.Windows.Visibility]::Visible
        $contentScroll.ScrollToTop()
    })

    $buttonBack.Add_Click({
        $advancedPage.Visibility = [System.Windows.Visibility]::Collapsed
        $mainPage.Visibility = [System.Windows.Visibility]::Visible
    })


    # Function to add a row with a checkbox and a license hyperlink to the license list
    function Create-CheckboxWithLink {
        param (
            [string]$checkBoxContent,
            [string]$linkText,
            [string]$url
        )

        $checkBox = New-Object System.Windows.Controls.CheckBox
        $checkBox.Content = $checkBoxContent
        $checkBox.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

        $hyperlink = New-Object System.Windows.Documents.Hyperlink
        $hyperlink.Inlines.Add($linkText)
        $hyperlink.Tag = $url  # Store the URL in the Tag property

        # "Open in new window" icon after the link text
        $linkIcon = New-Object System.Windows.Documents.Run ([string][char]0xE8A7)
        $linkIcon.FontFamily = "Segoe MDL2 Assets"
        $linkIcon.FontSize = 11
        $hyperlink.Inlines.Add(" ")
        $hyperlink.Inlines.Add($linkIcon)

        # Event handler that retrieves the URL from the Tag property
        $hyperlink.Add_Click({
            $clickedLink = $_.Source
            $linkUrl = $clickedLink.Tag
            if ($linkUrl) {
                Start-Process $linkUrl
            }
        })

        $linkBlock = New-Object System.Windows.Controls.TextBlock
        $linkBlock.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $linkBlock.Inlines.Add($hyperlink)
        [System.Windows.Controls.Grid]::SetColumn($linkBlock, 1)

        # The link sits next to the checkbox rather than inside it, so that
        # clicking the link does not toggle the checkbox.
        $linkColumn = New-Object System.Windows.Controls.ColumnDefinition
        $linkColumn.Width = [System.Windows.GridLength]::Auto
        $grid = New-Object System.Windows.Controls.Grid
        $grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
        $grid.ColumnDefinitions.Add($linkColumn)
        $null = $grid.Children.Add($checkBox)
        $null = $grid.Children.Add($linkBlock)

        $row = New-Object System.Windows.Controls.Border
        $row.Style = $window.FindResource('LicenseRow')
        $row.Child = $grid
        $null = $licenseList.Children.Add($row)

        return $checkBox
    }

    # Checkboxes, in display order
    $checkBoxPython = Create-CheckboxWithLink "Python" "Python License Agreement" "https://docs.python.org/3/license.html"
    $checkBoxQiskit = Create-CheckboxWithLink "Qiskit" "Qiskit License Agreement" "https://quantum.ibm.com/terms"

    if (-not $VSCode_license_status) {
        $checkBoxVSCode = Create-CheckboxWithLink "VSCode" "VSCode EULA" "https://code.visualstudio.com/license"
    }
    if (-not $Pyenv_license_status) {
        $checkBoxPyenv = Create-CheckboxWithLink "Pyenv-win" "Pyenv License Agreement" "https://github.com/pyenv-win/pyenv-win/blob/master/LICENSE"
    }
    if (-not $MVCR_license_status) {
        $checkBoxVisualC = Create-CheckboxWithLink "Visual C++ Redistributable" "Visual C++ License Agreement" "https://visualstudio.microsoft.com/license-terms/vs2022-cruntime/"
    }

    $checkBoxInstaller = Create-CheckboxWithLink "Qiskit Windows Installer" "Installer License Agreement" "https://github.com/ket-q/qiskit_windows_installer/blob/main/LICENSE"


    $global:checkSelection = $false


    $global:qiskit_selection = $null

    # Full path of the custom requirements file, $null when a version from the
    # list is used instead
    $global:custom_requirements = $null


    $apiUrl = "https://api.github.com/repos/ket-q/qiskit_windows_installer/contents/resources/config?ref=main"

    try {
        # 1. Fetch file list from GitHub
        $files = Invoke-RestMethod -Uri $apiUrl -Method Get

        # 2. Extract and format the version strings, newest version first
        # Converts "requirements_qiskit_1_4_5.txt" -> "qiskit_1.4.5" -> "qiskit_1.4.5" (replacing underscores with dots after the prefix)
        # Versions are compared as numbers, so that e.g. 2.10.0 sorts above 2.9.0
        $versions = $files | Where-Object { $_.name -match "qiskit_([\d_]+)" } | ForEach-Object {
            $rawVersion = $Matches[1] # e.g., "1_4_5"
            "qiskit_" + $rawVersion.Replace("_", ".") # e.g., "qiskit_1.4.5"
        } | Sort-Object { $_.Replace("qiskit_", "") -as [version] } -Descending

        # 3. Populate the ComboBox
        foreach ($v in $versions) {
            $item = New-Object System.Windows.Controls.ComboBoxItem
            # Show "Qiskit 2.6" for "qiskit_2.6.3", or the full version when
            # several patch releases of the same minor version are listed
            $fullVersion = $v.Replace("qiskit_", "")
            $minorVersion = $fullVersion -replace '^(\d+\.\d+)\..*$', '$1'
            $sameMinor = @($versions | Where-Object { $_ -like "qiskit_$minorVersion.*" })
            $item.Content = if ($sameMinor.Count -gt 1) { "Qiskit $fullVersion" } else { "Qiskit $minorVersion" }
            $item.ToolTip = "Qiskit $fullVersion"
            # Store the full version name in Tag, used for the installation
            $item.Tag = $v
            $null = $comboBox.Items.Add($item)
        }
    }
    catch {
        Write-Error "Failed to retrieve versions: $_"
    }


    # Checkbox event handler
    $checkBoxChangedHandler = {
        $allChecked = $true

        if (-not $checkBoxPython.IsChecked) { $allChecked = $false }
        if (-not $checkBoxQiskit.IsChecked) { $allChecked = $false }
        if (-not $checkBoxInstaller.IsChecked) { $allChecked = $false }
        if ($null -ne $checkBoxVSCode -and -not $checkBoxVSCode.IsChecked) { $allChecked = $false }
        if ($null -ne $checkBoxPyenv -and -not $checkBoxPyenv.IsChecked) { $allChecked = $false }
        if ($null -ne $checkBoxVisualC -and -not $checkBoxVisualC.IsChecked) { $allChecked = $false }
        $buttonProceed.IsEnabled = $allChecked -and $global:checkSelection

        # Tell the user what is still missing before they can continue
        if (-not $allChecked -and -not $global:checkSelection) {
            $hintText.Text = "Accept all license agreements and select a Qiskit version to continue."
        } elseif (-not $allChecked) {
            $hintText.Text = "Accept all license agreements to continue."
        } elseif (-not $global:checkSelection) {
            $hintText.Text = "Select a Qiskit version to continue."
        } else {
            $hintText.Text = ""
        }
    }

    # Event handler for selection changed
    $comboBox.Add_SelectionChanged({
        $selectedItem = $comboBox.SelectedItem
        $global:qiskit_selection = $($selectedItem.Tag)

        if ($null -ne $selectedItem) {
            $global:checkSelection = $true
        }

        & $checkBoxChangedHandler
    })

    $checkBoxInstaller.Add_Checked($checkBoxChangedHandler)
    $checkBoxPython.Add_Checked($checkBoxChangedHandler)
    $checkBoxQiskit.Add_Checked($checkBoxChangedHandler)
    if ($checkBoxPyenv)     { $checkBoxPyenv.Add_Checked($checkBoxChangedHandler) }
    if ($checkBoxVisualC)   { $checkBoxVisualC.Add_Checked($checkBoxChangedHandler) }
    if ($checkBoxVSCode)    { $checkBoxVSCode.Add_Checked($checkBoxChangedHandler) }


    $checkBoxInstaller.Add_Unchecked($checkBoxChangedHandler)
    $checkBoxPython.Add_Unchecked($checkBoxChangedHandler)
    $checkBoxQiskit.Add_Unchecked($checkBoxChangedHandler)
    if ($checkBoxPyenv)     { $checkBoxPyenv.Add_Unchecked($checkBoxChangedHandler) }
    if ($checkBoxVisualC)   { $checkBoxVisualC.Add_Unchecked($checkBoxChangedHandler) }
    if ($checkBoxVSCode)    { $checkBoxVSCode.Add_Unchecked($checkBoxChangedHandler) }

    # Show the initial hint
    & $checkBoxChangedHandler


    # Custom requirements file button: the selected file replaces the version
    # list. The Qiskit version is read from the file's qiskit==X.Y.Z pin.
    $buttonCustomRequirements.Add_Click({
        $fileDialog = New-Object Microsoft.Win32.OpenFileDialog
        $fileDialog.Title = "Select a custom requirements file"
        $fileDialog.Filter = "Requirements files (*.txt)|*.txt|All files (*.*)|*.*"
        if (-not $fileDialog.ShowDialog($window)) {
            return
        }

        $path = $fileDialog.FileName
        try {
            $pinned_version = Get-Pinned-Qiskit-Version -requirements_path $path
        } catch {
            $pinned_version = $null
        }
        if (-not $pinned_version) {
            $null = [System.Windows.MessageBox]::Show(
                $window,
                "The file $([System.IO.Path]::GetFileName($path)) does not pin an exact Qiskit version.`r`n`r`nAdd a line such as qiskit==2.5.2 (or qiskit[visualization]==2.5.2) and select the file again.",
                "Custom requirements file",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning)
            return
        }

        $global:custom_requirements = $path
        $global:qiskit_selection = "qiskit_$pinned_version"
        $global:checkSelection = $true

        $comboBox.IsEnabled = $false
        $customRequirementsText.Text = [System.IO.Path]::GetFileName($path)
        $buttonCustomRequirements.ToolTip = $path
        $buttonClearCustomRequirements.Visibility = [System.Windows.Visibility]::Visible
        $venv_name = 'qiskit_' + $pinned_version.Replace('.', '_') + '_custom'
        $customRequirementsInfo.Text = "Custom file: Qiskit $pinned_version will be installed in the venv $venv_name."
        $customRequirementsInfo.Visibility = [System.Windows.Visibility]::Visible

        & $checkBoxChangedHandler
    })

    # Go back to the version list
    $buttonClearCustomRequirements.Add_Click({
        $global:custom_requirements = $null
        $global:qiskit_selection = $comboBox.SelectedItem.Tag
        $global:checkSelection = $null -ne $comboBox.SelectedItem

        $comboBox.IsEnabled = $true
        $customRequirementsText.Text = "Select custom requirements file$([char]0x2026)"
        $buttonCustomRequirements.ToolTip = $null
        $buttonClearCustomRequirements.Visibility = [System.Windows.Visibility]::Collapsed
        $customRequirementsInfo.Visibility = [System.Windows.Visibility]::Collapsed

        & $checkBoxChangedHandler
    })


    # License acceptance tracking
    $global:acceptedLicense = $false

    $buttonProceed.Add_Click({
        $global:acceptedLicense = $true
        $window.Close()
    })

    $buttonCancel.Add_Click({
        $global:acceptedLicense = $false
        $window.Close()
    })

    $null = $window.ShowDialog()

    Log-Status "Selected qiskit version: $global:qiskit_selection"
    if ($global:custom_requirements) {
        Log-Status "Selected custom requirements file: $global:custom_requirements"
    }
    $open_notebook = [bool]$checkBoxOpenNotebook.IsChecked
    Log-Status "Open the setup notebook after installation: $open_notebook"

    if ($global:acceptedLicense) {
        Log-Status "User accepted the license agreements."
        return $true , $qiskit_selection, $global:custom_requirements, $open_notebook
    } else {
        Log-Status "User cancelled or closed the window."
        return $false , $qiskit_selection, $global:custom_requirements, $open_notebook
    }

}


# ======================================
# ================ MAIN ================
# ======================================

Log-Status "QIWI version: $qiskit_windows_installer_version"

#
# Step 1: Set install script execution policy
#

Write-Header 'Step 1/18: Set install script execution policy'
try {
    Set-ExecutionPolicy Bypass -Scope Process -Force

}
catch {
    $err_msg = (
                "Install script execution policy failed at Step 1",
                "Manual check required"
                ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
}

#
# Step 2: Check installation plaform
#

Write-Header 'Step 2/18: Check installation platform'
try {
    Check-Installation-Platform
} catch {
    $err_msg = (
                "Error when calling Check-Installation-Platform at Step 2",
                "Manual check required"
                ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
}

Write-Header 'Step 2b/18: Check installed software'

$VSCode_license_status = $false
$MVCR_license_status = $false
$Pyenv_license_status = $false

#False = the user needs to accept the licenses
#True = the user has already accepted the the licenses


if ((Test-Path $USER_CODE_EXE) -or (Test-Path $SYS_CODE_EXE)) {
    Log-Status "VS Code is installed."
    $VSCode_license_status = $true
} else {
    Log-Status "VS Code is not installed."
}




$CheckResult = Check-MVCR
switch ($CheckResult) {
    ([MVCRStatus]::NotInstalled) {
        Log-Status "Microsoft Visual C++ Redistributable (MVCR) was not detected. The latest version will be installed."
    }

    ([MVCRStatus]::Outdated) {
        Log-Status "An older version of Microsoft Visual C++ Redistributable is installed. The latest version will be installed."
    }

    ([MVCRStatus]::UpToDate) {
        Log-Status "Latest version of Microsoft Visual C++ Redistributable is already installed."
        $MVCR_license_status = $true

    }
}

if (Test-Path $PYENV_EXE) {
    Log-Status "Pyenv is already installed."
    $Pyenv_license_status = $true
} else {
    Log-Status "Pyenv is not installed."
}

#
# Step 3: Config window
#

Write-Header 'Step 3/18: Config window (licences and qiskit version)'
try {
    if ($UNATTENDED) {
        if (!$env:QIWI_QISKIT_VERSION) { throw 'QIWI_UNATTENDED=1 requires QIWI_QISKIT_VERSION' }
        $result, $qiskit_output, $custom_requirements, $open_notebook = $true, "qiskit_$env:QIWI_QISKIT_VERSION", $null, $true
        Log-Status "Unattended mode: installing $qiskit_output"
    } else {
        $result, $qiskit_output, $custom_requirements, $open_notebook = Config-window
    }
}
catch {
    $err_msg = (
        "Unable to open config windows in Step 3",
        "Manual intervention required."
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)

}

if (!$result){ #User didn't accept the software Licence, program should stop
    # A cancel is not an error, so exit here directly: Log-Err only exits when
    # it is given an error value, and would show the fatal-error notice.
    Log-Status 'User refused the software licences or closed the window in Step 3.'
    Log-Status 'Installation cancelled. Nothing was installed.'
    # Keep the console open so the user can read why the installer stopped
    Read-Host "Installation cancelled. Press Enter to close the console..."
    exit 1
    }

try {
    $qiskit_version, $qwi_vstr, $requirements_file, $req_URL = Setup-Qiskit -qiskit_output "$qiskit_output" -custom_requirements $custom_requirements

} catch {
    $err_msg = (
        "Unable to setup qiskit Step 3",
        "Manual intervention required."
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 4: Set up installer root directory structure
#

Write-Header 'Step 4/18: set up installer root folder structure'

try {
    if (!(Test-Path $ROOT_DIR)){
        New-Item -Path $ROOT_DIR -ItemType Directory
    }

} catch {
    $err_msg = (
        "Root folder setup error. Can't check $ROOT_DIR in Step 4",
        "Manual intervention required."
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)

}

try {
    $qinst_root_obj = get-item $ROOT_DIR

    # Check that $ROOT_DIR is a folder and not a file. Required if
    # the name already pre-existed in the filesystem.
    if ( !($qinst_root_obj.PSIsContainer) ) {
        $err_msg = (
            'Setup installer root folder structure failed in Step 4',
            "$ROOT_DIR is not a folder.",
            "Please move $ROOT_DIR out of the way and re-run the script."
            ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg
        }
} catch {
    $err_msg = (
        'Root folder setup failed in Step 4',
        "Can't check qinst_root_obj",
        "Manual intervention required."
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 4a: Create log directory
#


Write-Header 'Step 4a/18: set up log folder'
try {
    if ( !(Test-Path $LOG_DIR) ) {
        # Log folder does not exist yet => create
        New-Item -Path $LOG_DIR -ItemType Directory
    }
    if ( !(Test-Path $LOG_FILE) ) {
        # Log file does not exist yet => create
        New-Item $LOG_FILE -ItemType File
    }
    # Flag that logging is up-and-running
    $log_up = $true
}
catch {
    $err_msg = (
        "'Setup of log folder failed in Step 4a.",
        "Unable to set up $LOG_DIR.",
        "Manual intervention required."
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 4b: Set up the enclave folder
#

Write-Header 'Step 4b/18: set up enclave folder'
try {
    $ENCLAVE_DIR = Join-Path $ROOT_DIR -ChildPath $qwi_vstr
    if (!(Test-Path $ENCLAVE_DIR)) {
         $null = New-Item -Path $ENCLAVE_DIR -ItemType Directory
    }
    $null = Set-Location -Path $ENCLAVE_DIR
}
catch {
    $err_msg = (
        "Setup of enclave folder failed in Step 4b",
        "Unable to cd into $ENCLAVE_DIR.",
        "Manual intervention required."
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 5: Visual C++ Redistributable
#


Write-Header 'Step 5/18: Install Microsoft Visual C++ Redistributable (MVCR)'

$CheckResult = Check-MVCR

switch ($CheckResult) {
    ([MVCRStatus]::NotInstalled) {
        Log-Status "Microsoft Visual C++ Redistributable (MVCR) was not detected. Attempting to install the latest version."
        try {
            Install-MVCR
        } catch {
            $err_msg = (
                "Installation of MVCR failed in Step 5.1",
                "Manual intervention required."
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
    }

    ([MVCRStatus]::Outdated) {
        Log-Status "An older version of Microsoft Visual C++ Redistributable is installed. The latest version will be installed."
        try {
            #Uninstall-MVCR
            Install-MVCR
        } catch {
            $err_msg = (
                "Installation of MVCR failed in Step 5.2",
                "Manual intervention required."
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
    }

    ([MVCRStatus]::UpToDate) {
        Log-Status "Latest version is already installed."
    }
}

#
# Step 6: Visual Studio Code
#

Write-Header 'Step 6a/18: Install VSCode'


try {
    $env:NODE_OPTIONS ="--force-node-api-uncaught-exceptions-policy=true" #To prevent DEP0168 error
} catch {
    $err_msg = (
            'Initialization of node option failed at Step 6a',
            'Manual check required.'
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }

if (!((Test-Path $USER_CODE_EXE) -or (Test-Path $SYS_CODE_EXE))) {
    Log-Status 'VSCode not installed, running installer.'
    Install-VSCode
    Refresh-PATH
    # Ensure VScode installation succeeded:
    if (!(Test-Path $USER_CODE_EXE)) {
        $err_msg = (
            'VSCode installation failed in Step 6a',
            'Manual check required.'
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg
        } else {
        Log-Status 'VSCode installation succeeded.'
    }
} else {
    Log-Status 'VSCode already installed.'
}

if(Test-Path $SYS_CODE_EXE) {
        Log-Status "System-wide VScode already installed."
        $global:CODE_EXE = $SYS_CODE_EXE
	$global:CODE_CMD = $SYS_CODE_CMD
    } else {
        Log-Status "User VScode already installed."
        $global:CODE_EXE = $USER_CODE_EXE
        $global:CODE_CMD = $USER_CODE_CMD
	}

Log-Status 'Installing VSCode Python extension.'
Install-VSCode-Extension 'ms-python.python'

Log-Status 'Installing VSCode Jupyter extension.'
Install-VSCode-Extension 'ms-toolsai.jupyter'


Write-Header 'Step 6b/18: Preloading VSCode extensions'

# VS Code is only launched here to be ready for the notebook in Step 18
if (!$open_notebook) {
    Log-Status 'Skipped: the user chose not to open the setup notebook.'
} else {

try {
    Invoke-Native -Command $CODE_CMD -Arguments @('--disable-workspace-trust')
}
catch {
    $err_msg = (
        'Launching VS Code to preload extensions failed at Step 6b',
        'Manual check required.'
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
}

$timeout = 10
$elapsed = 0
$processes = $null
try {
    while (-not $processes -and $elapsed -lt $timeout) {
        $processes = Get-Process -Name "Code" -ErrorAction SilentlyContinue
        if (-not $processes) {
            Start-Sleep -Seconds 1
            $elapsed++
        }
    }

    if ($processes) {
        Add-Type -TypeDefinition @"
            using System;
            using System.Runtime.InteropServices;
            public class WinAPI {
                [DllImport("user32.dll")]
                public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
            }
"@
        foreach ($proc in $processes) {
            if ($proc.MainWindowHandle -ne 0) {
                [void][WinAPI]::ShowWindow($proc.MainWindowHandle, 6)
            }
        }
    }
} catch {
    $err_msg = (
            'Preloading visual studio code extension failed at Step 6b',
            'Manual check required.'
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        }
}


#
# Step 7: pyenv-win
#
Write-Header 'Step 7/18: Install pyenv-win'
if ( !(Test-Path $PYENV_EXE) ) {
    Log-Status 'pyenv-win not installed, running installer.'
    Install-pyenv-win
    Refresh-PATH
    Refresh-pyenv_Env
    # Ensure pyenv-win installation succeeded:
    if ( !(Test-Path $PYENV_EXE) ) {
        $err_msg = (
            'pyenv-win installation failed inside Step 7',
            'Manual check required.'
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
        } else {
        Log-Status 'pyenv-win installation succeeded.'
    }
} else {
    Log-Status 'pyenv-win already installed.'
}

#
# Step 8: pyenv support Python version
#

Write-Header "Step 8/18: Check if pyenv supports Python $python_version"
if ( !(Lookup-pyenv-Cache $python_version $ROOT_DIR) ) {
    $err_msg = (
        "availability-check of Python failed in Step 8",
        "Requested Python version $python_version not available with pyenv.",
        "Manual check required"
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 9: Setup Python for venv
#

Write-Header "Step 9/18: Set up Python $python_version for venv"

try {

    Invoke-Native -Command $PYENV_EXE -Arguments @('install', $python_version)
    Invoke-Native -Command $PYENV_EXE -Arguments @('local', $python_version)
}
catch {
    $err_msg = (
        'Python installation for pyenv failed in Step 9',
        "Manual check required"
        ) -join "`r`n"

    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

try {
    # Make sure that user's '.virtualenvs' folder exists or otherwise create it.
    $DOT_VENVS_DIR = Join-Path ${env:USERPROFILE} -ChildPath '.virtualenvs'
    if (!(Test-Path $DOT_VENVS_DIR)){
        New-Item -Path $DOT_VENVS_DIR -ItemType Directory
}

} catch {
    $err_msg = (
        "Check that .virtualenvs exists failed in Step 9",
        "Manual check required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
}
try {
    $dot_venvs_dir_obj = get-item $DOT_VENVS_DIR
} catch {
    $err_msg = (
        "Can't get-item DOT_VENVS_DIR in Step 9",
        "Manual check required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

try {
    # Check that '.virtualenvs' is a folder and not a file. Required if
    # the name already pre-existed in the filesystem.
    if ( !($dot_venvs_dir_obj.PSIsContainer) ) {
        $err_msg = (
            'Error in .virtualenvs check',
            "$DOT_VENVS_DIR is not a folder.",
            "Please move $DOT_VENVS_DIR out of the way and re-run the script."
            ) -join "`r`n"
            Log-Err -firstArg 'fatal' -secondArg $err_msg
        }
} catch {
    $err_msg = (
        "Check that .virtualenvs exists failed in Step 9",
        "Manual check required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
# Test whether a venv of name $qwi_vstr already exists and delete it.
# Note 1: VSCode etc. should not use the venv in that moment, but we don't
# actually check this.
# FIXME: If a Jupyter notebook is open, then the rm command on the venv
#        will fail.

try {
$MY_VENV_DIR = Join-Path ${DOT_VENVS_DIR} -ChildPath $qwi_vstr
    if (Test-Path $MY_VENV_DIR) {
        # A venv of that name seems to exist already -> remove
        #rm -R $MY_VENV_DIR
        # Remove-Item -Force -Recurse -Path $MY_VENV_DIR
        Get-ChildItem $MY_VENV_DIR -Recurse | Remove-Item -Force -Recurse
    }
}
catch {
    $err_msg = (
        "Unable to remove existing venv inside Step 9",
        "Path/venv: $MY_VENV_DIR"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

# Create and enter enclave folder $ROOT_DIR\$qwi_vstr. This is from where we
# will set up the virtual environment in .virtualenvs
try {
    $ENCLAVE_DIR = Join-Path $ROOT_DIR -ChildPath $qwi_vstr
    if ( !(Test-Path $ENCLAVE_DIR) ) {
         New-Item -Path $ENCLAVE -ItemType Directory
    }
    Set-Location -Path $ENCLAVE_DIR
}
catch {
    $err_msg = (
        "Unable to cd into $ENCLAVE_DIR.",
        "Manual intervention required."
        ) -join "`r`n"
        Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }


#
# Step 10: Download requirements_file
#


Write-Header "Step 10/18: Download $requirements_file"

try {
if ($custom_requirements) {
    # Use the custom requirements file selected by the user. A copy is kept in
    # the enclave folder, like a downloaded file.
    Log-Status "Copying custom requirements file $custom_requirements..."
    Copy-Item -LiteralPath $custom_requirements -Destination $requirements_file -Force
    Log-Status 'Copy DONE.'
} else {
# Download the requirements.txt file for the new venv
Download-File -source_URL "$req_URL" -target_name "$requirements_file"

if ((Get-Content $requirements_file -TotalCount 1).Substring(0,3) -eq '404') {
    $err_msg = (
        "The download file $requirements_file contains a 404 error at Step 10",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
}
}

} catch {
    $err_msg = (
        "Download of requirements file failed at Step 10",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }


#
# Step 11: Set up venv
#

# Create venv
Write-Header "Step 11/18: Set up venv $MY_VENV_DIR"
try {
    # create venv
    Invoke-Native -Command $PYENV_EXE -Arguments @('exec', $PYENV_PYTHON_EXE, '-m', 'venv', $MY_VENV_DIR)
    # activate venv
    & "${MY_VENV_DIR}\Scripts\activate.ps1"
    $VENV_PYTHON = "${MY_VENV_DIR}\Scripts\python.exe"
    $VENV_PIP = "${MY_VENV_DIR}\Scripts\pip.exe"

}
catch {
    $err_msg = (
        "Setting up venv failed at Step 11",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }


#
# Step 12: Update pip of venv
#

Write-Header "Step 12/18: update pip of venv $MY_VENV_DIR"
try {
    Invoke-Native -Command $VENV_PYTHON -Arguments @('-m', 'pip', 'install', '--upgrade', 'pip')

}
catch {
    $err_msg = (
        "Pip update failed at Step 12",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 13: Install Qiskit in venv
#



Write-Header "Step 13/18: install Qiskit in venv $MY_VENV_DIR"
try {
    Invoke-Native -Command $VENV_PIP -Arguments @('install', '-r', $requirements_file)
}
catch {
    $err_msg = (
        "Installation of Qiskit in venv $MY_VENV_DIR failed at Step 13",
        "Pip couldn't install the requirements_file",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 14: Install ipykernel module in venv
#

Write-Header "Step 14/18: install ipykernel module in venv $MY_VENV_DIR"
try {
    Invoke-Native -Command $VENV_PIP -Arguments @('install', 'ipykernel')
}
catch {
    $err_msg = (
        "Installation of ipykernel module in venv $MY_VENV_DIR failed at Step 14",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 15: Install ipykernel kernel in venv
#

Write-Header "Step 15/18: install ipykernel kernel in venv $MY_VENV_DIR"
try {

    Invoke-Native -Command $VENV_PYTHON -Arguments @('-m', 'ipykernel', 'install', '--user', '--name', $qwi_vstr, '--display-name', "`"$qwi_vstr`"")
}
catch {
    $err_msg = (
        "Installation of ipykernel in venv $MY_VENV_DIR failed at Step 15",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 16: Write installer version in pyvenv.cfg
#

Write-Header "Step 16/18: Write installer version in pyvenv.cfg"

try {
    $cfg_path = "$MY_VENV_DIR\pyvenv.cfg"
    Add-Content $cfg_path "qiskit_windows_installer_version = $QISKIT_WINDOWS_INSTALLER_VERSION"
} catch {

    $err_msg = (
        "Writing of installer version in pyvenv.cfg failed at Step 16",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)

}

#
# Step 17: Test the installation
#
Write-Header "Step 17/18: testing the installation in $MY_VENV_DIR"
Test-symeng-Module
try {
    & "${MY_VENV_DIR}\Scripts\activate.ps1"
    Test-qiskit-Version
} catch {
    $err_msg = (
        "Error for Test-Qiskit-version function at Step 17",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }


# Deactivate the Python venv
try {
    Invoke-Native -Command "${MY_VENV_DIR}\Scripts\deactivate.bat"

}
catch {
    $err_msg = (
        "Error when deactivating the python venv at Step 17",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'fatal' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }

#
# Step 18: Open VS Code with the notebook
#

Write-Header "Step 18/18: Open Visual Studio code with the notebook"
if (!$open_notebook) {
    Log-Status 'Skipped: the user chose not to open the setup notebook.'
} else {
try {
    $NoteBookURL = "https://raw.githubusercontent.com/ket-q/qiskit_windows_installer/refs/heads/main/resources/notebook/IBM_account_setup.ipynb"
    Invoke-WebRequest -Uri $NoteBookURL -OutFile "$env:USERPROFILE\Downloads\IBM_account_setup.ipynb"
    Invoke-Native -Command $CODE_CMD -Arguments @('--reuse-window', "$env:USERPROFILE\Downloads\IBM_account_setup.ipynb")
}
catch {
    $err_msg = (
        "'Error during opening of VS Code",
        "Open VScode by yourself with the IBM_Account_setup",
        "Manual intervention required"
        ) -join "`r`n"
    Log-Err -firstArg 'warn' -secondArg $err_msg -listArgs $($_.Exception.Message)
    }
}



Log-Status "INSTALLATION DONE."
Log-Status "You can close this window."

if (!$UNATTENDED) { Start-Sleep -Seconds 600 }