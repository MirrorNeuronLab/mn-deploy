# Run the Windows installer tests. They replace wsl, winget and podman with fakes
# and install nothing. CI runs this in Windows PowerShell 5.1 and in PowerShell 7.
$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.0
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

if (Get-Module -ListAvailable PSScriptAnalyzer) {
    $findings = @('install.ps1', 'uninstall.ps1' | ForEach-Object {
            Invoke-ScriptAnalyzer -Path (Join-Path $root $_) -Severity Error, ParseError
        })
    $findings | Format-Table -AutoSize | Out-Host
    if ($findings.Count) { throw 'PSScriptAnalyzer found errors.' }
}

$configuration = New-PesterConfiguration
$configuration.Run.Path = $PSScriptRoot
$configuration.Run.Throw = $true
$configuration.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $configuration
