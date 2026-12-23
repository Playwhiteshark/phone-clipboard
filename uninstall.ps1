# Removes Phone Clipboard from this PC: the tailnet route, the sign-in task and the running program.
#   .\uninstall.ps1                 keeps the settings and token in %USERPROFILE%\.phone-clipboard
#   .\uninstall.ps1 -RemoveConfig   deletes those too
param([switch]$RemoveConfig)
$ErrorActionPreference = 'Stop'
$taskName = 'Phone Clipboard receiver'
$dir = Join-Path $env:USERPROFILE '.phone-clipboard'
$cfgPath = Join-Path $dir 'config.txt'

$port = 47800
if (Test-Path $cfgPath) {
    $portLine = Get-Content $cfgPath | Where-Object { $_ -match '^\s*port\s*=' } | Select-Object -First 1
    if ($portLine) { $port = [int](($portLine -split '=', 2)[1].Trim()) }
}

$ts = (Get-Command tailscale -ErrorAction SilentlyContinue).Source
if (-not $ts) { $std = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'; if (Test-Path $std) { $ts = $std } }
if ($ts) {
    & $ts serve "--http=$port" off 2>$null | Out-Null
    "Tailnet route for port $port switched off"
}

if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    "Scheduled task '$taskName' removed"
}
Get-Process PhoneClipboard -ErrorAction SilentlyContinue | Stop-Process -Force
'Receiver stopped'

if ($RemoveConfig -and (Test-Path $dir)) {
    Remove-Item $dir -Recurse -Force
    "Deleted $dir"
} elseif (Test-Path $dir) {
    "Kept $dir (settings, token and log). Run with -RemoveConfig to delete it."
}
'Delete the two Shortcuts on the phone by hand.'
