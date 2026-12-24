# Sets Phone Clipboard up on this PC. Safe to run again: it keeps the existing token.
#   .\setup.ps1                                  build, start at sign-in, publish on the tailnet
#   .\setup.ps1 -Allow 100.64.0.2                only this Tailscale address may call (comma separated for more)
#   .\setup.ps1 -TaildropTo my-iphone            also send the address and token to the phone with Taildrop
#   .\setup.ps1 -NoServe                         skip Tailscale Serve (local use and testing)
#   .\setup.ps1 -Rebuild                         compile again even if the program is up to date
#   .\setup.ps1 -Python                          run the Python edition instead of the compiled program
#                                                (needs Python 3.9+ and Pillow; adds photo sets; see README)
# Needs no administrator rights.
#
# Two ports are used on purpose. The phone calls -Port on the tailnet (Tailscale Serve), and the
# program listens on the next port up, on 127.0.0.1. If both used one number, whichever of
# Tailscale and the program started second after a reboot could fail to open it.
param(
    [int]$Port = 47800,
    [switch]$Rebuild,
    [switch]$Python,
    [string[]]$Allow,
    [string]$TaildropTo,
    [switch]$NoServe
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$taskName = 'Phone Clipboard receiver'
$exe = Join-Path $root 'bin\PhoneClipboard.exe'
$dir = Join-Path $env:USERPROFILE '.phone-clipboard'
$cfgPath = Join-Path $dir 'config.txt'

function Find-Tailscale {
    $cmd = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $std = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path $std) { return $std }
    return $null
}

# 1. Stop the old copy, and build if the program is missing or older than its source.
#    Not rebuilding every time matters: each build is a new, never-seen file to antivirus software.
Get-Process PhoneClipboard -ErrorAction SilentlyContinue | Stop-Process -Force
Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -like '*phone_clipboard.py*' -and $_.CommandLine -notlike '*--port*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 300
$script = Join-Path $root 'python\phone_clipboard.py'
if ($Python) {
    $py = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $py) { throw 'Python is not installed (python not found). Install Python 3.9 or later, or run without -Python.' }
    $pyw = Join-Path (Split-Path $py) 'pythonw.exe'
    if (-not (Test-Path $pyw)) { throw "pythonw.exe was not found next to $py." }
    & $py -c "import sys, PIL; sys.exit(0 if sys.version_info >= (3, 9) else 1)" 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'The Python edition needs Python 3.9 or later with Pillow. Run: python -m pip install pillow' }
    "Using the Python edition: $script"
} else {
    $src = Join-Path $root 'src\Program.cs'
    if ($Rebuild -or -not (Test-Path $exe) -or (Get-Item $exe).LastWriteTimeUtc -lt (Get-Item $src).LastWriteTimeUtc) {
        & (Join-Path $root 'build.ps1') | Out-Null
        "Built $exe"
    } else { "Program is up to date: $exe" }
}
$localPort = $Port + 1

# 2. Settings. An existing token is kept, so shortcuts already on the phone keep working.
New-Item -ItemType Directory -Force $dir | Out-Null
if (-not (Test-Path $cfgPath)) {
    $raw = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($raw); $rng.Dispose()
    $token = [Convert]::ToBase64String($raw).Replace('+', '-').Replace('/', '_').TrimEnd('=')
    $lines = @(
        '# Phone Clipboard receiver settings. Restart the receiver after editing.',
        "port=$localPort",
        '# The phone sends this as: Authorization: Bearer <token>',
        "token=$token",
        '# Tailscale addresses allowed to call, comma separated. Empty = any device on the tailnet with the token.',
        "allow=$($Allow -join ',')"
    )
    [System.IO.File]::WriteAllLines($cfgPath, $lines, (New-Object System.Text.UTF8Encoding $false))
    "Created $cfgPath with a new token"
} else {
    $lines = [System.IO.File]::ReadAllLines($cfgPath)
    if ($PSBoundParameters.ContainsKey('Allow')) {
        $lines = $lines | ForEach-Object { if ($_ -match '^\s*allow\s*=') { "allow=$($Allow -join ',')" } else { $_ } }
        [System.IO.File]::WriteAllLines($cfgPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding $false))
    }
    $portLine = $lines | Where-Object { $_ -match '^\s*port\s*=' } | Select-Object -First 1
    if ($portLine) { $localPort = [int](($portLine -split '=', 2)[1].Trim()) }
    if ($localPort -eq $Port -and -not $NoServe) {
        # Older setups used one number for both. Move the program up one; the phone's URL stays the same.
        $localPort = $Port + 1
        $lines = $lines | ForEach-Object { if ($_ -match '^\s*port\s*=') { "port=$localPort" } else { $_ } }
        [System.IO.File]::WriteAllLines($cfgPath, [string[]]$lines, (New-Object System.Text.UTF8Encoding $false))
        "Moved the program to local port $localPort (the tailnet port stays $Port)"
    }
    "Kept $cfgPath (local port $localPort)"
}
$token = ((([System.IO.File]::ReadAllLines($cfgPath)) | Where-Object { $_ -match '^\s*token\s*=' } | Select-Object -First 1) -split '=', 2)[1].Trim()

# 3. Start at sign-in, for this user only, and start now.
$action = if ($Python) { New-ScheduledTaskAction -Execute $pyw -Argument ('"' + $script + '"') } else { New-ScheduledTaskAction -Execute $exe }
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings `
    -Description 'Phone Clipboard: lets an iPhone Shortcut set or read this PC''s clipboard over Tailscale.' -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
"Scheduled task '$taskName' registered and started"

# 4. Check it answers.
$ok = $false
foreach ($i in 1..20) {
    Start-Sleep -Milliseconds 250
    try {
        $r = Invoke-WebRequest "http://127.0.0.1:$localPort/health" -Headers @{ Authorization = "Bearer $token" } -UseBasicParsing -TimeoutSec 3
        if ($r.StatusCode -eq 200) { $ok = $true; break }
    } catch { }
}
if (-not $ok) { throw "The receiver did not answer on 127.0.0.1:$localPort. Read $dir\log.txt. If the program file is gone, your antivirus may have removed it: see docs\TROUBLESHOOTING.md." }
"Receiver answers on 127.0.0.1:$localPort"

# 5. Publish inside the tailnet.
$url = $null
if (-not $NoServe) {
    $ts = Find-Tailscale
    if (-not $ts) { throw 'Tailscale is not installed (tailscale.exe not found). Install it, or run again with -NoServe.' }
    & $ts serve --bg --yes "--http=$Port" "http://127.0.0.1:$localPort" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'tailscale serve failed. Is Tailscale signed in, and are MagicDNS and Serve enabled for the tailnet?' }
    $name = ((& $ts status --json | ConvertFrom-Json).Self.DNSName).TrimEnd('.')
    $url = "http://${name}:$Port/clip"
    "Published on the tailnet"
}

''
if ($url) { "Shortcut URL:  $url" } else { "Local URL:     http://127.0.0.1:$localPort/clip" }
"Token:         in $cfgPath (the line starting token=)"
'Next:          build the two Shortcuts, see docs\SHORTCUTS.md'

# 6. Optional: send the address and token to the phone, so nobody has to type 43 characters.
if ($TaildropTo) {
    if (-not $url) { throw '-TaildropTo needs Tailscale Serve; run without -NoServe.' }
    $tmp = Join-Path $env:TEMP 'Phone Clipboard setup.txt'
    [System.IO.File]::WriteAllLines($tmp, @("URL: $url", "Authorization: Bearer $token"))
    try {
        & (Find-Tailscale) file cp $tmp "${TaildropTo}:"
        if ($LASTEXITCODE -ne 0) { throw "Taildrop to $TaildropTo failed." }
        "Sent 'Phone Clipboard setup.txt' to $TaildropTo. Delete it from the phone after copying the values."
    } finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
}
