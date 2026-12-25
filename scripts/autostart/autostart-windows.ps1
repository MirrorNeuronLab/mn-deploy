# Start the MirrorNeuron runtime when you log in to Windows.
#
# Usage: powershell -ExecutionPolicy Bypass -File autostart-windows.ps1 [-Remove]
#
# Keep this file ASCII. Windows PowerShell reads a script without a byte order mark
# in the system's ANSI code page.
param([switch]$Remove)
$ErrorActionPreference = 'Stop'

$task = 'MirrorNeuron runtime'
if ($Remove) {
    if (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $task -Confirm:$false
    }
    Write-Host 'Autostart removed. A running runtime is left running.'
    return
}

$clientHome = $env:MN_HOME
if (-not $clientHome) { $clientHome = Join-Path $env:USERPROFILE '.mn' }
$clientHome = [IO.Path]::GetFullPath($clientHome).TrimEnd('\')
$mn = Join-Path $clientHome 'bin\mn.cmd'
if (-not [IO.File]::Exists((Join-Path $clientHome 'podman-machine'))) {
    throw "No runtime is installed in $clientHome."
}

# mn runtime start also starts the Podman machine. Single quotes are doubled for
# the command line of the task.
$quotedHome = $clientHome.Replace("'", "''")
$command = "`$env:MN_HOME = '$quotedHome'; " +
    "& '$($mn.Replace("'", "''"))' runtime start *> '$quotedHome\autostart.log'; exit `$LASTEXITCODE"
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoLogo -NoProfile -WindowStyle Hidden -EncodedCommand $encoded"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Principal $principal `
    -Settings $settings -Force | Out-Null

Start-ScheduledTask -TaskName $task
Write-Host "Autostart enabled. The runtime is starting now; see $clientHome\autostart.log"
