# Install MirrorNeuron on Windows. install.sh covers macOS and Linux.
#
#   irm https://mirrorneuron.io/install.ps1 | iex
#
# To pass options, turn the download into a script block:
#
#   & ([scriptblock]::Create((irm https://mirrorneuron.io/install.ps1))) --no-runtime
#
# Windows runs the Wasm client, Podman's CLI and llama.cpp. The runtime runs inside
# Podman's WSL2 machine, where this script runs the same install.sh as on Linux.
#
# Keep this file ASCII and free of `exit`: Windows PowerShell 5.1 reads it in the
# system's ANSI code page, and `exit` under `iex` closes the user's terminal.
[CmdletBinding()]
param(
    [switch]$NoRuntime,
    [switch]$NoStart,
    [switch]$NoWebUI,
    [switch]$DetectOnly,
    [switch]$Help,
    # Also accept the spellings of install.sh, such as --no-runtime.
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

# A child scope keeps these functions and settings out of the user's session.
& {
    param([hashtable]$Options, [string[]]$Arguments)

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $PSNativeCommandUseErrorActionPreference = $false

    $InstallScriptUrl = 'https://mirrorneuron.io/install.sh'
    $InstallCommand = 'irm https://mirrorneuron.io/install.ps1 | iex'
    $LlamaCommand = 'irm https://llama.app/install.ps1 | iex'
    $PodmanPackage = 'RedHat.Podman'
    # The oldest WSL release that Podman supports.
    $MinimumWsl = [version]'2.5.1'
    $WasmtimeVersion = '51.0.0'
    # Older clients left temporary files with this name, and older uninstallers kept them.
    $ClientTempFile = '^\.tmp[A-Za-z0-9]{6}$'
    $WasmtimeDigests = @{
        x86_64  = 'd2f5853a1cded9b1256b45cd57686b6855e69049ef07fd4ad78feb78dfa3aada'
        aarch64 = '6f59fea3e69543a24e95ed97de12b1ec3c693e58b261e660ae545c1187254cb9'
    }
    $WindowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    function Write-Line([string]$Text, [string]$Color) {
        if ($env:NO_COLOR -or -not $Color) { Write-Host $Text } else { Write-Host $Text -ForegroundColor $Color }
    }
    function Write-Step([string]$Text) { Write-Line "==> $Text" 'Cyan' }
    function Write-Success([string]$Text) { Write-Line "$([char]0x2713) $Text" 'Green' }
    function Write-Caution([string]$Text) { Write-Line "warning: $Text" 'Yellow' }
    function Write-Next([string]$Text) { Write-Line "Next: $Text" }

    function Stop-Install([string]$Message, [string]$Next) {
        $text = "error: $Message"
        if ($Next) { $text += "`nNext: $Next" }
        throw $text
    }

    function Show-Usage {
        Write-Host @"
Install MirrorNeuron on Windows.

Usage: install.ps1 [options]

By default this installs the client, llama.cpp and a local runtime. The runtime
uses Podman and WSL2, which are set up first when they are missing.

Options:
  --no-runtime    Client mode: CLI, API and client support. Skips WSL2, Podman
                  and llama.cpp.
  --no-start      Install the runtime without starting it.
  --no-web-ui     Skip the Web UI.
  --detect-only   Print installation status as JSON without making changes.
  -h, --help      Show this help.

PowerShell spellings such as -NoRuntime work too. To pass options to the
one-line installer:

  & ([scriptblock]::Create((irm https://mirrorneuron.io/install.ps1))) --no-runtime

Home: $env:USERPROFILE\.mn. Set MN_HOME to choose another directory.
"@
    }

    function Read-Option([hashtable]$Options, [string[]]$Arguments) {
        foreach ($argument in $Arguments) {
            switch ($argument) {
                '--no-runtime' { $Options.NoRuntime = $true }
                '--no-start' { $Options.NoStart = $true }
                '--no-web-ui' { $Options.NoWebUI = $true }
                '--detect-only' { $Options.DetectOnly = $true }
                { $_ -in '--help', '-h' } { $Options.Help = $true }
                # Nothing here asks a question, so there is nothing to confirm.
                { $_ -in '--yes', '-y' } { }
                default { Stop-Install "Unknown option: $argument" 'Run the installer with --help.' }
            }
        }
    }

    # --- Downloads -----------------------------------------------------------

    function Save-Url([string]$Url, [string]$Path) {
        Write-Verbose "Downloading $Url"
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Path
        } catch {
            Stop-Install "Could not download $Url. $($_.Exception.Message)" 'Check your connection and rerun the installer.'
        }
    }

    function Get-Sha256([string]$Path) {
        $stream = [IO.File]::OpenRead($Path)
        $hasher = [Security.Cryptography.SHA256]::Create()
        try {
            return ([BitConverter]::ToString($hasher.ComputeHash($stream)) -replace '-', '').ToLowerInvariant()
        } finally {
            $stream.Dispose()
            $hasher.Dispose()
        }
    }

    # Release versions have one source, install.sh. Read its defaults.
    function Get-InstallerPin([string]$Text, [string]$Name) {
        $pattern = '(?m)^' + $Name + '="\$\{' + $Name + ':-(v\d+\.\d+\.\d+)\}"\r?$'
        $match = [regex]::Match($Text, $pattern)
        if (-not $match.Success) {
            Stop-Install "install.sh does not name a release in $Name." 'Report this to the MirrorNeuron maintainers.'
        }
        return $match.Groups[1].Value
    }

    # --- Windows and WSL2 ----------------------------------------------------

    function Get-WindowsInfo {
        # An emulated process reports its own architecture, and the registry the PC's.
        $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        $machine = (Get-ItemProperty -Path $key -Name PROCESSOR_ARCHITECTURE).PROCESSOR_ARCHITECTURE
        $arch = switch ($machine) { 'AMD64' { 'x86_64' } 'ARM64' { 'aarch64' } default { '' } }
        $computer = Get-CimInstance Win32_ComputerSystem
        $processor = Get-CimInstance Win32_Processor | Select-Object -First 1
        return @{
            Build          = [Environment]::OSVersion.Version.Build
            Arch           = $arch
            Virtualization = [bool]($computer.HypervisorPresent -or $processor.VirtualizationFirmwareEnabled)
        }
    }

    function Assert-Windows($Info, [bool]$Runtime) {
        if (-not $Info.Arch) {
            Stop-Install 'MirrorNeuron needs a 64-bit x64 or ARM64 PC.'
        }
        if (-not $Runtime) { return }
        if ($Info.Build -lt 19041) {
            Stop-Install 'The runtime needs Windows 11, or Windows 10 version 2004 or later.' 'Update Windows, or install only the client with --no-runtime.'
        }
        if ($Info.Build -lt 22000) {
            Write-Caution "Podman's documentation asks for Windows 11. Windows 10 may not work."
        }
        # ARM64 firmware does not report this setting reliably.
        if ($Info.Arch -eq 'x86_64' -and -not $Info.Virtualization) {
            Stop-Install 'Hardware virtualization is off, and WSL2 needs it.' 'Turn on virtualization (Intel VT-x or AMD-V) in the PC firmware settings, then rerun the installer.'
        }
    }

    function Get-WslVersion {
        if (-not (Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue)) { return $null }
        # Older releases print UTF-16, which arrives with a null after each letter.
        $text = (& wsl.exe --version | Out-String).Replace("`0", '')
        if ($LASTEXITCODE -ne 0) { return $null }
        # The labels are translated, but WSL's own version always comes first.
        $match = [regex]::Match($text, '\d+\.\d+\.\d+')
        if (-not $match.Success) { return $null }
        return [version]$match.Value
    }

    function Test-VirtualMachinePlatform {
        $feature = Get-CimInstance Win32_OptionalFeature -Filter "Name='VirtualMachinePlatform'" -ErrorAction SilentlyContinue
        if (-not $feature -or $feature.InstallState -ne 1) { return $false }
        # Windows adds this service only after the restart that finishes the setup.
        return [bool](Get-Service vmcompute -ErrorAction SilentlyContinue)
    }

    function Get-WslState {
        # Without WSL, wsl.exe can wait for a key press. Ask Windows first.
        if (-not (Test-VirtualMachinePlatform)) { return 'missing' }
        $version = Get-WslVersion
        if (-not $version) { return 'missing' }
        if ($version -lt $MinimumWsl) { return 'outdated' }
        return 'ready'
    }

    function Enable-Wsl {
        Write-Step 'Turning on WSL2. Windows asks for administrator approval.'
        $commands = '$env:WSL_UTF8 = 1; wsl.exe --update; wsl.exe --install --no-distribution; exit $LASTEXITCODE'
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($commands))
        try {
            $process = Start-Process $WindowsPowerShell -Verb RunAs -Wait -PassThru -ArgumentList '-NoProfile', '-EncodedCommand', $encoded
        } catch {
            Stop-Install 'WSL2 was not turned on, because administrator approval was not given.' "Rerun $InstallCommand and approve the prompt."
        }
        # 3010 and 1641 mean success with a restart, which the caller detects.
        if ($process.ExitCode -notin 0, 3010, 1641) {
            Stop-Install "wsl --install failed with code $($process.ExitCode)." 'Run wsl --install --no-distribution in an administrator terminal and read its message.'
        }
    }

    # Returns false when Windows must restart first.
    function Initialize-Wsl {
        $state = Get-WslState
        if ($state -eq 'missing') {
            Enable-Wsl
            $state = Get-WslState
            if ($state -eq 'missing') { return $false }
        }
        if ($state -eq 'outdated') {
            Write-Step 'Updating WSL. This stops any running WSL distribution.'
            & wsl.exe --update | Out-Host
            if ((Get-WslState) -ne 'ready') {
                Stop-Install "WSL is older than $MinimumWsl, which Podman needs." 'Run wsl --update, then rerun the installer.'
            }
        }
        Write-Success 'WSL2 is ready'
        return $true
    }

    # --- Podman --------------------------------------------------------------

    function Get-Podman {
        $command = Get-Command podman.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($command) { return $command.Path }
        return $null
    }

    # An installer changes PATH in the registry, not in this running session.
    function Update-SessionPath {
        $entries = @($env:Path -split ';')
        foreach ($scope in 'Machine', 'User') {
            foreach ($entry in ([Environment]::GetEnvironmentVariable('Path', $scope) -split ';')) {
                if ($entry -and $entries -notcontains $entry) { $entries += $entry }
            }
        }
        $env:Path = ($entries | Where-Object { $_ }) -join ';'
    }

    function Install-Podman {
        $podman = Get-Podman
        if ($podman) {
            Write-Success 'Podman is ready'
            return $podman
        }
        if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
            Stop-Install 'winget is missing, and it installs Podman.' 'Install "App Installer" from the Microsoft Store, then rerun the installer.'
        }
        Write-Step 'Installing the Podman CLI. Windows may ask for administrator approval.'
        & winget.exe install -e --id $PodmanPackage --source winget --accept-source-agreements --accept-package-agreements | Out-Host
        $code = $LASTEXITCODE
        Update-SessionPath
        $podman = Get-Podman
        if (-not $podman) {
            Stop-Install "winget did not install Podman (code $code)." "Run winget install -e --id $PodmanPackage, then rerun the installer."
        }
        Write-Success 'Podman is installed'
        return $podman
    }

    function Get-PodmanMachine([string]$Podman) {
        $text = & $Podman machine list --format json | Out-String
        if ($LASTEXITCODE -ne 0) {
            Stop-Install 'Podman could not list its machines.' 'Run podman machine list and resolve its error.'
        }
        if (-not $text.Trim()) { return $null }
        # Windows PowerShell returns a JSON array as one object, so unroll it.
        $machines = @(ConvertFrom-Json $text | ForEach-Object { $_ } | Where-Object { $_.VMType -eq 'wsl' })
        $default = $machines | Where-Object { $_.Default } | Select-Object -First 1
        if ($default) { return $default }
        return $machines | Select-Object -First 1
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

    function Start-PodmanMachine([string]$Podman) {
        if (-not (Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue)) {
            Stop-Install 'The Windows OpenSSH client is missing, and Podman needs it.' 'Add "OpenSSH Client" under Settings > System > Optional features, then rerun the installer.'
        }
        $machine = Get-PodmanMachine $Podman
        if (-not $machine) {
            Write-Step 'Creating the Podman machine. This downloads its Linux image.'
            & $Podman machine init | Out-Host
            if ($LASTEXITCODE -ne 0) {
                Stop-Install 'Podman could not create its machine.' 'Resolve the error above, then rerun the installer.'
            }
            $machine = Get-PodmanMachine $Podman
        }
        if (-not $machine) {
            Stop-Install 'The Podman machine is missing after setup.' 'Run podman machine list, then rerun the installer.'
        }
        if ((Open-PodmanMachine $Podman $machine.Name $machine.Running) -ne 0) {
            Stop-Install 'The Podman machine did not start.' "Run podman machine stop $($machine.Name), then podman machine start $($machine.Name), and resolve its error."
        }
        Write-Success "The Podman machine $($machine.Name) is running"
        return $machine.Name
    }

    # --- Client --------------------------------------------------------------

    function Get-ClientHome {
        $path = $env:MN_HOME
        if (-not $path) { $path = Join-Path $env:USERPROFILE '.mn' }
        $path = [IO.Path]::GetFullPath($path).TrimEnd('\')
        if ($path -notmatch '^[A-Za-z]:\\.') {
            Stop-Install 'MN_HOME must be a folder on a drive with a letter.' 'Unset MN_HOME, or choose a folder such as C:\Users\you\.mn.'
        }
        return $path
    }

    function Get-InstallRole([string]$ClientHome) {
        $file = Join-Path $ClientHome 'install_metadata.json'
        if (-not [IO.File]::Exists($file)) { return $null }
        return ([IO.File]::ReadAllText($file) | ConvertFrom-Json).install_role
    }

    function Save-Wasmtime([string]$Stage, [string]$Arch) {
        $name = "wasmtime-v$WasmtimeVersion-$Arch-windows"
        $archive = Join-Path $Stage 'wasmtime.zip'
        Save-Url "https://github.com/bytecodealliance/wasmtime/releases/download/v$WasmtimeVersion/$name.zip" $archive
        if ((Get-Sha256 $archive) -ne $WasmtimeDigests[$Arch]) {
            Stop-Install 'The Wasmtime download failed its checksum.' 'Rerun the installer.'
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, (Join-Path $Stage 'engine'))
        [IO.File]::Copy((Join-Path $Stage "engine\$name\wasmtime.exe"), (Join-Path $Stage 'bin\wasmtime.exe'))
        Remove-Item -LiteralPath $archive, (Join-Path $Stage 'engine') -Recurse -Force -ErrorAction SilentlyContinue
    }

    function Save-Component([string]$Command, [string]$Package, [string]$Version, [string]$Directory) {
        foreach ($file in "$Command.wasm", "$Command.wasm.sha256") {
            $target = Join-Path $Directory $file
            if ($env:MN_CLIENT_DIST_DIR) {
                Copy-Item -LiteralPath (Join-Path $env:MN_CLIENT_DIST_DIR $file) -Destination $target
            } else {
                Save-Url ('https://artifactregistry.googleapis.com/download/v1/projects/mirrorneuron-public-packages/locations/us-central1/' +
                    "repositories/mirrorneuron-binaries/files/$Package%3A$Version%3A${file}:download?alt=media") $target
            }
        }
        $module = Join-Path $Directory "$Command.wasm"
        $expected = ([IO.File]::ReadAllText("$module.sha256").Trim() -split '\s+')[0]
        if ($expected -notmatch '^[A-Fa-f0-9]{64}$' -or (Get-Sha256 $module) -ne $expected) {
            Stop-Install "$Command.wasm failed its checksum." 'Rerun the installer.'
        }
    }

    function Test-UnusedFolder([string]$Path) {
        if (-not [IO.Directory]::Exists($Path)) { return $true }
        if ([IO.Directory]::GetDirectories($Path).Length) { return $false }
        $others = @([IO.Directory]::GetFiles($Path) | Split-Path -Leaf | Where-Object { $_ -cnotmatch $ClientTempFile })
        return $others.Count -eq 0
    }

    function Install-Client([string]$ClientHome, [string]$Arch, [string]$InstallScript, [bool]$ClientOnly) {
        Write-Step "Installing the client in $ClientHome"
        $role = Get-InstallRole $ClientHome
        if ($role) {
            if ($role -ne 'client') {
                Stop-Install "$ClientHome holds a different kind of installation." 'Choose another folder with MN_HOME.'
            }
        } elseif (-not (Test-UnusedFolder $ClientHome)) {
            Stop-Install "$ClientHome is not empty and holds no client." 'Choose an empty folder with MN_HOME.'
        } else {
            # Claim the folder first, so that a rerun can continue after a failure.
            [void][IO.Directory]::CreateDirectory($ClientHome)
            [IO.File]::WriteAllText((Join-Path $ClientHome 'install_metadata.json'),
                "{`"install_role`":`"client`",`"install_type`":`"binary`"}`n")
        }

        # With a runtime, its own API server answers on this port already.
        $packages = [ordered]@{ 'mn-client-support' = 'mn-client-support'; 'mn' = 'mn-cli' }
        if ($ClientOnly) { $packages['mn-api'] = 'mn-api' }
        $versions = @{
            'mn-client-support' = Get-InstallerPin $InstallScript 'MN_DEFAULT_CLIENT_VERSION'
            'mn'                = Get-InstallerPin $InstallScript 'MN_DEFAULT_CLI_VERSION'
            'mn-api'            = Get-InstallerPin $InstallScript 'MN_DEFAULT_API_VERSION'
        }

        # Each installation gets a new folder, and the shims move to it last. A running
        # API server stays paired with its own files.
        $releases = Join-Path $ClientHome 'client-releases'
        $release = 'wasm.' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $stage = Join-Path $releases $release
        $bin = Join-Path $stage 'bin'
        [void][IO.Directory]::CreateDirectory($bin)
        try {
            Save-Wasmtime $stage $Arch
            foreach ($command in $packages.Keys) {
                Save-Component $command $packages[$command] $versions[$command] $bin
            }
            # Do not redirect stderr: Windows PowerShell turns it into an error here.
            $launcher = & (Join-Path $bin 'wasmtime.exe') run -C cache=n (Join-Path $bin 'mn-client-support.wasm') --print-windows-launcher
            if ($LASTEXITCODE -ne 0 -or -not $launcher) {
                Stop-Install "Client release $($versions['mn-client-support']) does not support Windows yet." 'Install again when a newer client release is available.'
            }
            [IO.File]::WriteAllLines((Join-Path $bin 'launch-wasm.ps1'), [string[]]$launcher)
        } catch {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
            throw
        }

        # Windows blocks unsigned .ps1 files by default, but not a .cmd shim.
        $shims = Join-Path $ClientHome 'bin'
        [void][IO.Directory]::CreateDirectory($shims)
        foreach ($command in $packages.Keys) {
            $shim = @(
                '@echo off'
                'setlocal'
                'rem PowerShell 7 sets a module path that Windows PowerShell cannot use.'
                'set "PSModulePath="'
                ('"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass ' +
                "-File `"%~dp0..\client-releases\$release\bin\launch-wasm.ps1`" $command %*")
            )
            [IO.File]::WriteAllLines((Join-Path $shims "$command.cmd"), [string[]]$shim)
        }

        # A client-only installation can come before this one.
        if (-not $ClientOnly) { Remove-Item -LiteralPath (Join-Path $shims 'mn-api.cmd') -Force -ErrorAction SilentlyContinue }

        & (Join-Path $shims 'mn-client-support.cmd') init-client | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Stop-Install 'The client could not finish its setup.' 'Resolve the error above, then rerun the installer.'
        }
        & (Join-Path $shims 'mn.cmd') --version | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Stop-Install 'The installed mn command did not run.' 'Resolve the error above, then rerun the installer.'
        }
        Remove-OldRelease $releases $release
        Add-UserPath $shims
        Write-Success 'The client is installed'
    }

    function Remove-OldRelease([string]$Releases, [string]$Current) {
        foreach ($directory in [IO.Directory]::GetDirectories($Releases)) {
            if ((Split-Path -Leaf $directory) -eq $Current) { continue }
            try {
                # Windows refuses to rename a folder in use, so a running client keeps its files.
                $retired = Join-Path $Releases ('.old.' + [guid]::NewGuid().ToString('N'))
                [IO.Directory]::Move($directory, $retired)
                [IO.Directory]::Delete($retired, $true)
            } catch {
                Write-Verbose "Keeping $directory, which is in use."
            }
        }
    }

    function Add-UserPath([string]$Directory) {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
        try {
            # Read the raw value, so that entries such as %USERPROFILE%\bin survive.
            $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $entries = @($raw -split ';' | Where-Object { $_ })
            if ($entries -notcontains $Directory) {
                $value = (@($Directory) + $entries) -join ';'
                $key.SetValue('Path', $value, [Microsoft.Win32.RegistryValueKind]::ExpandString)
                # Setting any variable this way tells open programs to reload PATH.
                [Environment]::SetEnvironmentVariable('MN_PATH_REFRESH', $null, 'User')
            }
        } finally {
            $key.Dispose()
        }
        if (@($env:Path -split ';') -notcontains $Directory) { $env:Path = "$Directory;$env:Path" }
    }

    # --- llama.cpp -----------------------------------------------------------

    # llama.cpp runs on Windows itself, where it can use any supported GPU. Its own
    # installer calls `exit` on errors, so give it a separate process.
    function Install-Llama {
        Write-Step 'Installing llama.cpp for Windows with its own installer'
        & $WindowsPowerShell -NoProfile -ExecutionPolicy Bypass -Command $LlamaCommand | Out-Host
        $code = $LASTEXITCODE
        if ($code -eq 0 -and [IO.File]::Exists((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\llama.exe'))) {
            Write-Success 'llama.cpp is installed as llama.exe'
        } else {
            Write-Caution "llama.cpp was not installed (code $code). The rest of the installation continues."
            Write-Next "To try again later, run: $LlamaCommand"
        }
    }

    # --- Runtime -------------------------------------------------------------

    # Podman forwards the exit code. Keep double quotes out of $Command, because
    # Windows PowerShell drops them from arguments.
    function Invoke-Machine([string]$Podman, [string]$Machine, [string]$Command) {
        & $Podman machine ssh $Machine $Command | Out-Host
        return $LASTEXITCODE
    }

    function Copy-ToMachine([string]$Podman, [string]$Machine, [string]$Path, [string]$Target) {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $Podman
        $info.Arguments = "machine ssh $Machine `"umask 077; mkdir -p ~/.cache && cat > $Target`""
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $process = [Diagnostics.Process]::Start($info)
        $bytes = [IO.File]::ReadAllBytes($Path)
        $stream = $process.StandardInput.BaseStream
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Dispose()
        $process.WaitForExit()
        $digest = & $Podman machine ssh $Machine "sha256sum $Target" | Out-String
        if ($process.ExitCode -ne 0 -or -not $digest.StartsWith((Get-Sha256 $Path))) {
            Stop-Install "Could not copy $(Split-Path -Leaf $Path) into the Podman machine." 'Rerun the installer.'
        }
    }

    function Install-Runtime([string]$Podman, [string]$Machine, [string]$ScriptPath, [hashtable]$Options) {
        Write-Step 'Installing the runtime in the Podman machine. This can take several minutes.'
        # install.sh expects these tools, and Podman's Linux image may leave some out.
        $prepare = 'missing=; for pair in curl:curl tar:tar xz:xz awk:gawk find:findutils ps:procps-ng; do ' +
        'command -v ${pair%%:*} >/dev/null 2>&1 || missing=$missing\ ${pair#*:}; done; ' +
        '[ -z ${missing:+x} ] || sudo -n dnf -y install $missing || exit; ' +
        # With WSL 3, this machine can lack the CPU, memory and process limits, and Podman
        # then refuses each container that asks for one. Turn cgroups off to ignore them.
        'conf=/etc/containers; [ $(id -u) = 0 ] || conf=~/.config/containers; ' +
        'conf=$conf/containers.conf.d/90-mirror-neuron-cgroups.conf; ' +
        'limits=$(podman info --format {{.Host.CgroupControllers}}) || exit; changed=; ' +
        'case $limits in *cpu*memory*pids*) [ ! -e $conf ] || { rm $conf && changed=1; } ;; ' +
        '*) [ -e $conf ] || { mkdir -p ${conf%/*} && ' +
        'printf \[containers\]\\ncgroups=\\047disabled\\047\\n > $conf && changed=1; } || exit; ' +
        'echo This WSL release does not support container limits. Jobs run without them. ;; esac; ' +
        # WSL passes on the DNS search domains of Windows. If the server of one does not answer, as
        # with two VPNs, each lookup between the containers takes 10 seconds and Core gives up.
        'dns=${conf%/*}/90-mirror-neuron-dns.conf; [ -e $dns ] || { mkdir -p ${dns%/*} && ' +
        'printf \[containers\]\\ndns_searches=\[\\047.\\047\]\\n > $dns && changed=1; } || exit; ' +
        # Mirrored networking uses the only seccomp listener that Linux allows, and the sandbox
        # of a Docker worker needs its own.
        'mode=$(wslinfo --networking-mode 2>/dev/null); [ x$mode != xmirrored ] || ' +
        'echo Jobs that use a Docker worker cannot run while WSL uses networkingMode=mirrored.; ' +
        # The Podman service reads its settings when it starts. Containers keep running.
        'user=--user; [ $(id -u) != 0 ] || user=--system; ' +
        '[ -z $changed ] || systemctl $user try-restart podman.service || exit; ' +
        # Podman creates this folder as root, and the runtime adds its startup service there.
        'units=~/.config/systemd; [ ! -e $units ] || [ -w $units/user ] || sudo -n chown -R $(id -u):$(id -g) $units'
        if ((Invoke-Machine $Podman $Machine $prepare) -ne 0) {
            Stop-Install 'Could not prepare the Podman machine.' 'Resolve the error above, then rerun the installer.'
        }
        $target = '~/.cache/mn-install.sh'
        Copy-ToMachine $Podman $Machine $ScriptPath $target
        $command = "bash $target --yes"
        if ($Options.NoStart) { $command += ' --no-start' }
        if ($Options.NoWebUI) { $command += ' --no-web-ui' }
        if ((Invoke-Machine $Podman $Machine $command) -ne 0) {
            Stop-Install 'The runtime installation failed.' 'Resolve the error above, then rerun the installer.'
        }
        Write-Success 'The runtime is installed'
    }

    # --- Entry ---------------------------------------------------------------

    function Get-InstallStatus {
        $clientHome = Get-ClientHome
        $podman = Get-Podman
        $running = $false
        $wsl = Get-WslState
        if ($podman -and $wsl -ne 'missing') {
            $machine = Get-PodmanMachine $podman
            $running = [bool]($machine -and $machine.Running)
        }
        return [ordered]@{
            installed         = [IO.File]::Exists((Join-Path $clientHome 'bin\mn.cmd'))
            install_role      = Get-InstallRole $clientHome
            runtime_installed = [IO.File]::Exists((Join-Path $clientHome 'podman-machine'))
            wsl               = $wsl
            podman_installed  = [bool]$podman
            podman_running    = $running
            llama_installed   = [IO.File]::Exists((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\llama.exe'))
        }
    }

    function Install-MirrorNeuron([hashtable]$Options) {
        $runtime = -not $Options.NoRuntime
        $clientHome = Get-ClientHome
        $info = Get-WindowsInfo
        Assert-Windows $info $runtime
        if ($runtime) {
            if (-not (Initialize-Wsl)) {
                Write-Caution 'Windows must restart to finish turning on WSL2.'
                Write-Next "Restart this PC, then run the same command again: $InstallCommand"
                Write-Host '      If you already restarted, check that virtualization is on in the PC firmware settings.'
                return
            }
            $podman = Install-Podman
            $machine = Start-PodmanMachine $podman
        }

        $scriptPath = Join-Path ([IO.Path]::GetTempPath()) ('mn-install.' + [guid]::NewGuid().ToString('N') + '.sh')
        try {
            Save-Url $InstallScriptUrl $scriptPath
            Install-Client $clientHome $info.Arch ([IO.File]::ReadAllText($scriptPath)) (-not $runtime)
            if ($runtime) {
                Install-Llama
                Install-Runtime $podman $machine $scriptPath $Options
            }
        } finally {
            Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue
        }

        if (-not $runtime) {
            Write-Success 'MirrorNeuron client installed'
            Write-Next 'mn node add <HOST> --token <RUNTIME_NODE_TOKEN>'
            return
        }
        # The launcher reads this file to find the runtime.
        [IO.File]::WriteAllText((Join-Path $clientHome 'podman-machine'), "$machine`n")
        if ($Options.NoStart) {
            Write-Success 'MirrorNeuron installed'
            Write-Next 'mn runtime start'
            return
        }
        # Starting also saves the connection, so the credential stays in the launcher.
        & (Join-Path $clientHome 'bin\mn.cmd') runtime start | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Stop-Install 'The runtime is installed, but this PC could not connect to it.' 'Run mn runtime start and resolve its error.'
        }
        Write-Success 'MirrorNeuron installed; runtime running'
        if (-not $Options.NoWebUI) { Write-Host '  Web UI: http://localhost:55173' }
        Write-Next 'mn node list'
    }

    Read-Option $Options $Arguments
    if ($Options.Help) {
        Show-Usage
        return
    }
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        Stop-Install 'This installer is for Windows.' 'On macOS or Linux, use install.sh.'
    }
    # Windows PowerShell on Windows 10 can still start with older protocols only.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Tools in WSL print UTF-8. Without a console there is nothing to set.
    $encoding = [Console]::OutputEncoding
    try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { Write-Verbose 'Keeping the output encoding.' }
    $previous = @{ WSL_UTF8 = $env:WSL_UTF8; CONTAINERS_MACHINE_PROVIDER = $env:CONTAINERS_MACHINE_PROVIDER }
    $env:WSL_UTF8 = '1'
    $env:CONTAINERS_MACHINE_PROVIDER = 'wsl'
    try {
        if ($Options.DetectOnly) {
            Get-InstallStatus | ConvertTo-Json -Compress
        } else {
            Install-MirrorNeuron $Options
        }
    } finally {
        foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
        try { [Console]::OutputEncoding = $encoding } catch { Write-Verbose 'Keeping the output encoding.' }
    }
} -Options @{
    NoRuntime  = [bool]$NoRuntime
    NoStart    = [bool]$NoStart
    NoWebUI    = [bool]$NoWebUI
    DetectOnly = [bool]$DetectOnly
    Help       = [bool]$Help
} -Arguments $Arguments
