# Removes Phone Clipboard from this PC: the tailnet route, the sign-in task and the running program.
#   .\uninstall.ps1                 keeps the settings and token in %USERPROFILE%\.phone-clipboard
#   .\uninstall.ps1 -RemoveConfig   deletes those too
#   .\uninstall.ps1 -Port 47900     if setup was run with another tailnet port
param([switch]$RemoveConfig, [int]$Port = 47800)
$ErrorActionPreference = 'Stop'
$taskName = 'Phone Clipboard receiver'
$dir = Join-Path $env:USERPROFILE '.phone-clipboard'
$cfgPath = Join-Path $dir 'config.txt'

$port = $Port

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
Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -like '*phone_clipboard.py*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
'Receiver stopped'

if ($RemoveConfig -and (Test-Path $dir)) {
    Remove-Item $dir -Recurse -Force
    "Deleted $dir"
} elseif (Test-Path $dir) {
    "Kept $dir (settings, token and log). Run with -RemoveConfig to delete it."
}
'Delete the two Shortcuts on the phone by hand.'
