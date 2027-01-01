# Remove MirrorNeuron from Windows. uninstall.sh covers macOS and Linux.
#
#   irm https://mirrorneuron.io/uninstall.ps1 | iex
#
# WSL, Podman, its machine and llama.cpp stay, because other programs may use them.
#
# Keep this file ASCII and free of `exit`: Windows PowerShell 5.1 reads it in the
# system's ANSI code page, and `exit` under `iex` closes the user's terminal.
[CmdletBinding()]
param(
    [switch]$NoRuntime,
    [switch]$Yes,
    [switch]$Help,
    # Also accept the spellings of uninstall.sh, such as --no-runtime.
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

# A child scope keeps these functions and settings out of the user's session.
& {
    param([hashtable]$Options, [string[]]$Arguments)

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $PSNativeCommandUseErrorActionPreference = $false

    $UninstallScriptUrl = 'https://mirrorneuron.io/uninstall.sh'
    # Older clients left temporary files with this name. They can hold a credential.
    $ClientTempFile = '^\.tmp[A-Za-z0-9]{6}$'

    function Write-Line([string]$Text, [string]$Color) {
        if ($env:NO_COLOR -or -not $Color) { Write-Host $Text } else { Write-Host $Text -ForegroundColor $Color }
    }
    function Write-Step([string]$Text) { Write-Line "==> $Text" 'Cyan' }
    function Write-Success([string]$Text) { Write-Line "$([char]0x2713) $Text" 'Green' }
    function Write-Caution([string]$Text) { Write-Line "warning: $Text" 'Yellow' }

    function Stop-Uninstall([string]$Message, [string]$Next) {
        $text = "error: $Message"
        if ($Next) { $text += "`nNext: $Next" }
        throw $text
    }

    function Show-Usage {
        Write-Host @"
Remove MirrorNeuron from Windows.

Usage: uninstall.ps1 [options]

Options:
  --no-runtime   Remove only the Windows client and keep the runtime.
  --yes, -y      Do not ask for confirmation.
  -h, --help     Show this help.

Home: $env:USERPROFILE\.mn. Set MN_HOME to choose another directory.
"@
    }

    function Read-Option([hashtable]$Options, [string[]]$Arguments) {
        foreach ($argument in $Arguments) {
            switch ($argument) {
                '--no-runtime' { $Options.NoRuntime = $true }
                { $_ -in '--yes', '-y' } { $Options.Yes = $true }
                { $_ -in '--help', '-h' } { $Options.Help = $true }
                default { Stop-Uninstall "Unknown option: $argument" 'Run the uninstaller with --help.' }
            }
        }
    }

    function Get-ClientHome {
        $path = $env:MN_HOME
        if (-not $path) { $path = Join-Path $env:USERPROFILE '.mn' }
        $path = [IO.Path]::GetFullPath($path).TrimEnd('\')
        if ($path -notmatch '^[A-Za-z]:\\.' -or $path -eq $env:USERPROFILE.TrimEnd('\')) {
            Stop-Uninstall 'Refusing to remove a protected folder.' 'Set MN_HOME to the MirrorNeuron folder.'
        }
        $file = Join-Path $path 'install_metadata.json'
        if (-not [IO.File]::Exists($file) -or ([IO.File]::ReadAllText($file) | ConvertFrom-Json).install_role -ne 'client') {
            Stop-Uninstall "$path holds no MirrorNeuron client." 'Set MN_HOME to the MirrorNeuron folder.'
        }
        return $path
    }

    function Invoke-Podman([string]$Podman, [string[]]$Arguments) {
        & $Podman $Arguments | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Stop-Uninstall "podman $($Arguments[0..1] -join ' ') failed. Nothing was removed from Windows." 'Resolve the error above and rerun, or remove only the client with --no-runtime.'
        }
    }

    # Windows can reserve a range of ports while WSL starts. If the machine's SSH port is in
    # that range, WSL cannot forward it: the machine runs, but refuses every connection.
    function Test-BlockedPort([int]$Port) {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), $Port
        try {
            $listener.Start()
            return $false
        } catch {
            # A port in normal use reports AddressAlreadyInUse.
            if ($_.Exception.GetBaseException().SocketErrorCode -ne 'AccessDenied') { return $false }
        } finally {
            $listener.Stop()
        }
        # Never report a port that answers.
        $client = New-Object Net.Sockets.TcpClient
        try {
            $client.Connect('127.0.0.1', $Port)
            return $false
        } catch {
            return $true
        } finally {
            $client.Close()
        }
    }

    # Start the machine if needed, and return the exit code of Podman.
    function Open-PodmanMachine([string]$Podman, [string]$Machine, [bool]$Running) {
        $code = 0
        if (-not $Running) {
            Write-Step 'Starting the Podman machine'
            & $Podman machine start $Machine | Out-Host
            $code = $LASTEXITCODE
        }
        $port = (& $Podman machine inspect --format '{{.SSHConfig.Port}}' $Machine | Out-String).Trim()
        if ($LASTEXITCODE -eq 0 -and $port -match '^\d+$' -and (Test-BlockedPort $port)) {
            Write-Caution "Windows reserved port $port, which the Podman machine uses. The machine restarts on another port."
            & $Podman machine stop $Machine | Out-Host
            # Podman replaces an unavailable port only when it starts a stopped machine.
            if ($LASTEXITCODE -eq 0) { & $Podman machine start $Machine | Out-Host }
            $code = $LASTEXITCODE
        }
        return $code
    }

    function Remove-Runtime([string]$Machine) {
        $command = Get-Command podman.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $command) {
            Stop-Uninstall 'Podman is missing, so the runtime cannot be removed.' 'Install Podman again, or remove only the client with --no-runtime.'
        }
        $podman = $command.Path
        $state = & $podman machine inspect --format '{{.State}}' $Machine | Out-String
        if ($LASTEXITCODE -ne 0) {
            Write-Caution "The Podman machine $Machine no longer exists, so its runtime is already gone."
            return
        }
        if ((Open-PodmanMachine $podman $Machine ($state.Trim() -eq 'running')) -ne 0) {
            Stop-Uninstall 'The Podman machine did not start. Nothing was removed from Windows.' "Run podman machine stop $Machine, then podman machine start $Machine, and resolve its error. To remove only the client, use --no-runtime."
        }
        Write-Step 'Removing the runtime from the Podman machine'
        # Keep double quotes out of this command: Windows PowerShell drops them.
        Invoke-Podman $podman @('machine', 'ssh', $Machine,
            "umask 077; mkdir -p ~/.cache && curl --proto '=https' -fsSL $UninstallScriptUrl -o ~/.cache/mn-uninstall.sh && bash ~/.cache/mn-uninstall.sh --yes")
    }

    function Remove-UserPath([string]$Directory) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
        try {
            $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $entries = @($raw -split ';' | Where-Object { $_ })
            if ($entries -contains $Directory) {
                $value = @($entries | Where-Object { $_ -ne $Directory }) -join ';'
                $key.SetValue('Path', $value, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                # Setting any variable this way tells open programs to reload PATH.
                [Environment]::SetEnvironmentVariable('MN_PATH_REFRESH', $null, 'User')
            }
        } finally {
            $key.Dispose()
        }
        $env:Path = @($env:Path -split ';' | Where-Object { $_ -ne $Directory }) -join ';'
    }

    function Remove-Client([string]$ClientHome) {
        Write-Step 'Removing the client, its connection and downloaded results'
        $bin = Join-Path $ClientHome 'bin'
        # Remove the metadata last, so that a rerun can continue after a failure.
        $items = @('client-releases', 'outputs', 'logs', 'client.json', '.client.lock', 'api.token',
            'podman-machine', 'bin\mn.cmd', 'bin\mn-api.cmd', 'bin\mn-client-support.cmd')
        $items += @([IO.Directory]::GetFiles($ClientHome) | Split-Path -Leaf | Where-Object { $_ -cmatch $ClientTempFile })
        $items += 'install_metadata.json'
        foreach ($item in $items) {
            $path = Join-Path $ClientHome $item
            if (-not (Test-Path -LiteralPath $path)) { continue }
            try {
                Remove-Item -LiteralPath $path -Recurse -Force
            } catch {
                Stop-Uninstall "Could not remove $path. $($_.Exception.Message)" 'Close every program that uses mn, then rerun the uninstaller.'
            }
        }
        Remove-UserPath $bin
        # Keep anything that the installer did not create.
        foreach ($directory in $bin, $ClientHome) {
            if ([IO.Directory]::Exists($directory) -and -not [IO.Directory]::GetFileSystemEntries($directory).Length) {
                [IO.Directory]::Delete($directory)
            }
        }
    }

    Read-Option $Options $Arguments
    if ($Options.Help) {
        Show-Usage
        return
    }
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        Stop-Uninstall 'This uninstaller is for Windows.' 'On macOS or Linux, use uninstall.sh.'
    }

    $clientHome = Get-ClientHome
    $machineFile = Join-Path $clientHome 'podman-machine'
    $hasRuntime = [IO.File]::Exists($machineFile)
    Write-Caution 'This permanently removes MirrorNeuron components and configuration.'
    if (-not $Options.Yes -and (Read-Host 'Are you sure you want to proceed? [y/N]') -notin 'y', 'yes') {
        Write-Caution 'Uninstallation cancelled.'
        return
    }

    # Tools in WSL print UTF-8. Without a console there is nothing to set.
    $encoding = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { Write-Verbose 'Keeping the output encoding.' }
    $provider = $env:CONTAINERS_MACHINE_PROVIDER
    $env:CONTAINERS_MACHINE_PROVIDER = 'wsl'
    try {
        if ($hasRuntime -and -not $Options.NoRuntime) {
            Remove-Runtime ([IO.File]::ReadAllText($machineFile).Trim())
        }
        Remove-Client $clientHome
    } finally {
        [Environment]::SetEnvironmentVariable('CONTAINERS_MACHINE_PROVIDER', $provider)
        try { [Console]::OutputEncoding = $encoding } catch { Write-Verbose 'Keeping the output encoding.' }
    }
    Write-Success 'MirrorNeuron removed'
    if ($hasRuntime -and $Options.NoRuntime) {
        Write-Host '  The runtime is still installed in the Podman machine.'
    } elseif ($hasRuntime) {
        Write-Host '  WSL, Podman and llama.cpp are still installed. If nothing else uses them:'
        Write-Host '    podman machine rm'
        Write-Host '    winget uninstall -e --id RedHat.Podman'
        Write-Host '    Remove-Item $env:LOCALAPPDATA\Microsoft\WindowsApps\llama.exe'
    }
} -Options @{
    NoRuntime = [bool]$NoRuntime
    Yes       = [bool]$Yes
    Help      = [bool]$Help
} -Arguments $Arguments
