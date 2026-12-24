# Tests for several photos sent together (the Python receiver). Run with Windows PowerShell 5.1:
#   powershell -NoProfile -STA -File tests\test-photo-sets.ps1 -Base http://127.0.0.1:47811 -GraceSeconds 6 -KeepMinutes 0.5
# Start a receiver for it with short timers so the test takes a minute, not a quarter of an hour:
#   python python\phone_clipboard.py --port 47811 --grace-seconds 6 --keep-minutes 0.5
# It overwrites the clipboard while it runs.
param([Parameter(Mandatory)][string]$Base, [double]$GraceSeconds = 60, [double]$KeepMinutes = 15)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, System.Windows.Forms

$cfg = Get-Content "$env:USERPROFILE\.phone-clipboard\config.txt"
$token = (($cfg | Where-Object { $_ -match '^token=' }) -replace '^token=', '').Trim()
$photoDir = "$env:USERPROFILE\.phone-clipboard\photos"
$script:fail = 0

function Send([byte[]]$Body, [string]$Type) {
    $r = [System.Net.HttpWebRequest]::Create("$Base/clip")
    $r.Method = 'POST'; $r.Timeout = 30000; $r.Proxy = $null
    $r.Headers['Authorization'] = "Bearer $token"
    if ($Type) { $r.ContentType = $Type }
    $r.ContentLength = $Body.Length
    $s = $r.GetRequestStream(); $s.Write($Body, 0, $Body.Length); $s.Close()
    $resp = $r.GetResponse()
    $reader = New-Object System.IO.StreamReader $resp.GetResponseStream()
    $text = $reader.ReadToEnd(); $resp.Close()
    $text
}
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { "PASS  $Name" } else { $script:fail++; "FAIL  $Name  $Detail" }
}
function Picture([int]$w, [int]$h, [System.Drawing.Imaging.ImageFormat]$fmt) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::Teal); $g.Dispose()
    $ms = New-Object System.IO.MemoryStream; $bmp.Save($ms, $fmt); $bmp.Dispose()
    ,$ms.ToArray()
}
function Saved { if (Test-Path $photoDir) { @(Get-ChildItem $photoDir -File).Count } else { 0 } }
function Words([string]$s) { ,[System.Text.Encoding]::UTF8.GetBytes($s) }

$a = Picture 200 100 ([System.Drawing.Imaging.ImageFormat]::Jpeg)
$b = Picture 210 110 ([System.Drawing.Imaging.ImageFormat]::Jpeg)
$c = Picture 220 120 ([System.Drawing.Imaging.ImageFormat]::Png)

[void](Send (Words 'start') 'text/plain'); Start-Sleep 6
Check 'text from the phone removes saved photos' ((Saved) -eq 0) "left: $(Saved)"

[void](Send $a)
Check 'one photo is not written to disk' ((Saved) -eq 0) "found: $(Saved)"
[void](Send $b)
$reply = Send $c
$drop = [System.Windows.Forms.Clipboard]::GetFileDropList()
$missing = @($drop | Where-Object { -not (Test-Path -LiteralPath $_) }).Count
Check 'three photos arrive as a set of three files' ($reply -match 'photo 3 of a set' -and $drop.Count -eq 3 -and $missing -eq 0) "reply [$reply] files: $($drop.Count)"
Check 'saved files are the photos as sent' ($drop.Count -eq 3 -and (Get-Item -LiteralPath $drop[0]).Length -eq $a.Length -and (Get-Item -LiteralPath $drop[2]).Length -eq $c.Length -and $drop[0] -like '*.jpg' -and $drop[2] -like '*.png')
$img = [System.Windows.Forms.Clipboard]::GetImage()
Check 'the latest photo is also there as a picture' ($img -and $img.Width -eq 220 -and $img.Height -eq 120)

[System.Windows.Forms.Clipboard]::SetText('something else copied on the PC')
Start-Sleep 1
Check 'photos stay during the grace period' ((Saved) -eq 3) "found: $(Saved)"
"      waiting $($GraceSeconds + 8) s for the grace period"
Start-Sleep ($GraceSeconds + 8)
Check 'photos are deleted after the PC clipboard is replaced' ((Saved) -eq 0) "left: $(Saved)"
Check 'what was copied on the PC is left alone' ([System.Windows.Forms.Clipboard]::GetText() -eq 'something else copied on the PC')

[void](Send $a); Start-Sleep 7
[void](Send $b)
Check 'a photo sent later is not joined to the earlier one' ((Saved) -eq 0 -and [System.Windows.Forms.Clipboard]::GetFileDropList().Count -eq 0) "found: $(Saved)"
[void](Send $c)
Check 'a new set starts' ((Saved) -eq 2) "found: $(Saved)"
[void](Send (Words 'text after photos') 'text/plain')
Check 'the next thing from the phone deletes the set at once' ((Saved) -eq 0) "left: $(Saved)"

[void](Send $a); [void](Send $b)
Check 'a set is on disk before the time limit' ((Saved) -eq 2) "found: $(Saved)"
"      waiting $([int]($KeepMinutes * 60 + 8)) s for the time limit"
Start-Sleep ($KeepMinutes * 60 + 8)
Check 'the set is deleted at the time limit' ((Saved) -eq 0) "left: $(Saved)"
Check 'and the clipboard no longer points at the deleted files' ([System.Windows.Forms.Clipboard]::GetFileDropList().Count -eq 0)

if ($script:fail) { "$($script:fail) FAILED"; exit 1 } else { 'ALL PASSED' }
