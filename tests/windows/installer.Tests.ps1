# Unit tests for install.ps1 and uninstall.ps1. Run them with run.ps1.
BeforeAll {
    $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

    # Load the functions without running the installer.
    function Read-Function([string]$Path) {
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if ($errors) { throw ($errors | Out-String) }
        $found = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
        return ($found | ForEach-Object { $_.Extent.Text }) -join "`n"
    }
    . ([scriptblock]::Create((Read-Function (Join-Path $root 'install.ps1'))))

    $MinimumWsl = [version]'2.5.1'
    $PodmanPackage = 'RedHat.Podman'
    $InstallCommand = 'install'
    Mock Write-Host { }
}

Describe 'uninstall.ps1' {
    It 'parses' {
        { Read-Function (Join-Path $root 'uninstall.ps1') } | Should -Not -Throw
    }
}

Describe 'Options' {
    It 'accepts the spelling of install.sh: <Argument>' -TestCases @(
        @{ Argument = '--no-runtime'; Name = 'NoRuntime' }
        @{ Argument = '--no-start'; Name = 'NoStart' }
        @{ Argument = '--no-web-ui'; Name = 'NoWebUI' }
        @{ Argument = '--detect-only'; Name = 'DetectOnly' }
        @{ Argument = '--help'; Name = 'Help' }
    ) {
        $options = @{}
        Read-Option $options @($Argument)
        $options[$Name] | Should -BeTrue
    }

    It 'rejects an unknown option' {
        { Read-Option @{} @('--nope') } | Should -Throw '*Unknown option: --nope*'
    }

    It 'binds every spelling when run as a script block' {
        $script = [IO.File]::ReadAllText((Join-Path $root 'install.ps1'))
        { & ([scriptblock]::Create($script)) --help } | Should -Not -Throw
        { & ([scriptblock]::Create($script)) -Help } | Should -Not -Throw
        { & ([scriptblock]::Create($script)) --nope } | Should -Throw '*Unknown option*'
    }
}

Describe 'Release pins' {
    It 'reads <_> from install.sh' -ForEach 'MN_DEFAULT_CLIENT_VERSION', 'MN_DEFAULT_CLI_VERSION', 'MN_DEFAULT_API_VERSION' {
        $text = [IO.File]::ReadAllText((Join-Path $root 'install.sh'))
        Get-InstallerPin $text $_ | Should -Match '^v\d+\.\d+\.\d+$'
    }
}

Describe 'WSL2' {
    BeforeEach {
        Mock Enable-Wsl { }
        $script:updates = 0
        function wsl.exe { $script:updates++ }
    }

    It 'is <State> for WSL <Version>, platform on: <Platform>' -TestCases @(
        @{ Version = '2.6.0'; Platform = $true; State = 'ready' }
        @{ Version = '2.5.1'; Platform = $true; State = 'ready' }
        @{ Version = '2.4.9'; Platform = $true; State = 'outdated' }
        @{ Version = '2.6.0'; Platform = $false; State = 'missing' }
        @{ Version = $null; Platform = $true; State = 'missing' }
    ) {
        Mock Get-WslVersion { if ($Version) { [version]$Version } }
        Mock Test-VirtualMachinePlatform { $Platform }
        Get-WslState | Should -Be $State
    }

    It 'changes nothing when it is ready' {
        Mock Get-WslState { 'ready' }
        Initialize-Wsl | Should -BeTrue
        Should -Invoke Enable-Wsl -Times 0 -Exactly
        $script:updates | Should -Be 0
    }

    It 'asks for a restart when turning it on is not enough' {
        Mock Get-WslState { 'missing' }
        Initialize-Wsl | Should -BeFalse
        Should -Invoke Enable-Wsl -Times 1 -Exactly
    }

    It 'continues without a restart when Windows needs none' {
        $script:states = 'missing', 'ready'
        Mock Get-WslState { $script:states[0]; $script:states = @($script:states | Select-Object -Skip 1) }
        Initialize-Wsl | Should -BeTrue
        Should -Invoke Enable-Wsl -Times 1 -Exactly
    }

    It 'updates an old release without turning anything on' {
        $script:states = 'outdated', 'ready'
        Mock Get-WslState { $script:states[0]; $script:states = @($script:states | Select-Object -Skip 1) }
        Initialize-Wsl | Should -BeTrue
        Should -Invoke Enable-Wsl -Times 0 -Exactly
        $script:updates | Should -Be 1
    }
}

Describe 'Podman' {
    BeforeEach {
        Mock Update-SessionPath { }
        $script:winget = @()
        function winget.exe { $script:winget += , $args; $global:LASTEXITCODE = 0 }
    }

    It 'keeps an existing installation' {
        Mock Get-Podman { 'C:\podman.exe' }
        Install-Podman | Should -Be 'C:\podman.exe'
        $script:winget.Count | Should -Be 0
    }

    It 'installs the CLI package with winget' {
        $script:paths = $null, 'C:\podman.exe'
        Mock Get-Podman { $script:paths[0]; $script:paths = @($script:paths | Select-Object -Skip 1) }
        Install-Podman | Should -Be 'C:\podman.exe'
        ($script:winget[0] -join ' ') | Should -BeLike 'install -e --id RedHat.Podman *'
    }

    It 'explains a failed installation' {
        Mock Get-Podman { }
        { Install-Podman } | Should -Throw '*winget did not install Podman*'
    }

    It 'explains a missing winget' {
        Mock Get-Podman { }
        Mock Get-Command { } -ParameterFilter { $Name -eq 'winget.exe' }
        { Install-Podman } | Should -Throw '*winget is missing*'
    }
}

Describe 'Podman machine in <_>' -ForEach 'install.ps1', 'uninstall.ps1' {
    BeforeAll {
        . ([scriptblock]::Create((Read-Function (Join-Path $root $_))))
    }

    BeforeEach {
        $script:calls = @()
        $script:codes = @{ start = @(0); stop = @(0) }
        function Invoke-FakePodman {
            $action = $args[1]
            if ($action -eq 'inspect') { $global:LASTEXITCODE = 0; return '51146' }
            $script:calls += $action
            $global:LASTEXITCODE = $script:codes[$action][0]
            $script:codes[$action] = @($script:codes[$action] | Select-Object -Skip 1)
        }
    }

    It 'leaves a machine alone that runs and answers' {
        Mock Test-BlockedPort { $false }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $true | Should -Be 0
        $script:calls.Count | Should -Be 0
    }

    It 'starts a stopped machine once' {
        Mock Test-BlockedPort { $false }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $false | Should -Be 0
        $script:calls -join ' ' | Should -Be 'start'
    }

    It 'restarts a running machine whose port Windows reserved' {
        Mock Test-BlockedPort { $true }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $true | Should -Be 0
        $script:calls -join ' ' | Should -Be 'stop start'
        Should -Invoke Test-BlockedPort -ParameterFilter { $Port -eq 51146 } -Times 1 -Exactly
    }

    It 'recovers when Windows reserves the port during the start' {
        $script:codes.start = @(125, 0)
        Mock Test-BlockedPort { $true }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $false | Should -Be 0
        $script:calls -join ' ' | Should -Be 'start stop start'
    }

    It 'reports a start that failed for another reason' {
        $script:codes.start = @(125)
        Mock Test-BlockedPort { $false }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $false | Should -Be 125
        $script:calls -join ' ' | Should -Be 'start'
    }

    It 'reports a machine that did not stop' {
        $script:codes.stop = @(125)
        Mock Test-BlockedPort { $true }
        Open-PodmanMachine 'Invoke-FakePodman' 'default' $true | Should -Be 125
        $script:calls -join ' ' | Should -Be 'stop'
    }

    It 'does not call a free or used port blocked' {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
        $listener.Start()
        $port = $listener.LocalEndpoint.Port
        try { Test-BlockedPort $port | Should -BeFalse } finally { $listener.Stop() }
        Test-BlockedPort $port | Should -BeFalse
    }
}

Describe 'Reinstall' {
    BeforeAll {
        # Load both scripts' settings and functions. Later definitions win, so keep them apart.
        $ClientTempFile = '^\.tmp[A-Za-z0-9]{6}$'
        $script:uninstall = [scriptblock]::Create((Read-Function (Join-Path $root 'uninstall.ps1')))
    }

    BeforeEach {
        $script:folder = Join-Path ([IO.Path]::GetTempPath()) ('mn-test-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:folder)
        function Add-Item([string]$Name) { [IO.File]::WriteAllText((Join-Path $script:folder $Name), 'x') }
    }

    AfterEach {
        Remove-Item -LiteralPath $script:folder -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'accepts a missing or empty folder' {
        Test-UnusedFolder $script:folder | Should -BeTrue
        Test-UnusedFolder (Join-Path $script:folder 'missing') | Should -BeTrue
    }

    It 'accepts a folder that holds only what an older client left' {
        Add-Item '.tmpAb12Cd'
        Add-Item '.tmpzzzzz9'
        Test-UnusedFolder $script:folder | Should -BeTrue
        # The installer removes nothing.
        [IO.Directory]::GetFiles($script:folder).Length | Should -Be 2
    }

    It 'refuses a folder that holds <_>' -ForEach 'notes.txt', '.tmp', '.tmpAb12C', '.tmpAb12Cde', '.tmpAb12Cd.txt', 'a.tmpAb12Cd' {
        Add-Item '.tmpAb12Cd'
        Add-Item $_
        Test-UnusedFolder $script:folder | Should -BeFalse
    }

    It 'refuses a folder whose name only looks like a leftover file' {
        [void][IO.Directory]::CreateDirectory((Join-Path $script:folder '.tmpAb12Cd'))
        Test-UnusedFolder $script:folder | Should -BeFalse
    }

    It 'can install again after a removal' {
        Add-Item 'install_metadata.json'
        Add-Item 'client.json'
        Add-Item '.tmpAb12Cd'
        & {
            . $script:uninstall
            function Remove-UserPath { }
            Remove-Client $script:folder
        }
        [IO.Directory]::Exists($script:folder) | Should -BeFalse
        Test-UnusedFolder $script:folder | Should -BeTrue
    }

    It 'keeps other files when it removes a client' {
        foreach ($name in 'install_metadata.json', '.tmpAb12Cd', '.tmpnotes.txt', 'notes.txt') { Add-Item $name }
        & {
            . $script:uninstall
            function Remove-UserPath { }
            Remove-Client $script:folder
        }
        ([IO.Directory]::GetFiles($script:folder) | Split-Path -Leaf | Sort-Object) -join ',' | Should -Be '.tmpnotes.txt,notes.txt'
    }
}
