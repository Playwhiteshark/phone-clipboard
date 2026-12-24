# End-to-end test of the running receiver. Run with Windows PowerShell 5.1:
#   powershell -NoProfile -STA -File tests\test.ps1 [-Base http://127.0.0.1:47801]
# It overwrites the clipboard while it runs and puts the previous text back at the end.
param([string]$Base)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing, System.Windows.Forms

$cfg = Get-Content "$env:USERPROFILE\.phone-clipboard\config.txt"
$token = (($cfg | Where-Object { $_ -match '^token=' }) -replace '^token=', '').Trim()
if (-not $Base) { $Base = 'http://127.0.0.1:' + (($cfg | Where-Object { $_ -match '^port=' }) -replace '^port=', '').Trim() }
$script:fail = 0

function Call([string]$Method, [string]$Path, [byte[]]$Body, [string]$Type, [string]$Auth = "Bearer $token") {
    $r = [System.Net.HttpWebRequest]::Create("$Base$Path")
    $r.Method = $Method; $r.Timeout = 30000; $r.Proxy = $null
    if ($Auth) { $r.Headers['Authorization'] = $Auth }
    if ($Body) {
        if ($Type) { $r.ContentType = $Type }
        $r.ContentLength = $Body.Length
        try { $s = $r.GetRequestStream(); $s.Write($Body, 0, $Body.Length); $s.Close() } catch { }
    }
    try { $resp = $r.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response; if (-not $resp) { return @{ Status = 0; Bytes = [byte[]]@(); Type = ''; Error = $_.Exception.Message } } }
    $ms = New-Object System.IO.MemoryStream
    $resp.GetResponseStream().CopyTo($ms)
    $out = @{ Status = [int]$resp.StatusCode; Bytes = $ms.ToArray(); Type = $resp.ContentType; Kind = $resp.Headers['X-Clip-Kind'] }
    $resp.Close()
    $out
}
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { "PASS  $Name" } else { $script:fail++; "FAIL  $Name  $Detail" }
}
function Utf8([string]$s) { ,[System.Text.Encoding]::UTF8.GetBytes($s) }
function MakeImage([int]$w, [int]$h, [System.Drawing.Imaging.ImageFormat]$fmt, [int]$orientation = 0) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::Teal)
    $g.FillRectangle([System.Drawing.Brushes]::Orange, 0, 0, [int]($w / 2), [int]($h / 2)); $g.Dispose()
    if ($orientation) {
        $pi = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([System.Drawing.Imaging.PropertyItem])
        $pi.Id = 0x0112; $pi.Type = 3; $pi.Len = 2; $pi.Value = [BitConverter]::GetBytes([uint16]$orientation)
        $bmp.SetPropertyItem($pi)
    }
    $ms = New-Object System.IO.MemoryStream; $bmp.Save($ms, $fmt); $bmp.Dispose()
    ,$ms.ToArray()
}

$before = $null; try { $before = Get-Clipboard -Raw } catch { }

# --- access control ---
Check 'health with token'            ((Call GET '/health').Status -eq 200)
Check 'no token is refused'          ((Call GET '/clip' $null $null '').Status -eq 401)
Check 'wrong token is refused'       ((Call GET '/clip' $null $null 'Bearer nope').Status -eq 401)
Check 'unknown path is 404'          ((Call GET '/other').Status -eq 404)
Check 'DELETE is 405'                ((Call DELETE '/clip').Status -eq 405)

# --- text ---
$text = "Hello from the phone`nline two: caf$([char]0xE9) $([char]0x4F60)$([char]0x597D) $([char]::ConvertFromUtf32(0x1F600))"
$r = Call POST '/clip' (Utf8 $text) 'text/plain'
Check 'push text accepted'           ($r.Status -eq 200) "status $($r.Status)"
$got = [System.Windows.Forms.Clipboard]::GetText()
Check 'laptop clipboard holds text'  ($got -eq $text.Replace("`n", "`r`n")) "got [$got]"
$r = Call GET '/clip'
Check 'pull text'                    ($r.Status -eq 200 -and $r.Kind -eq 'text' -and [System.Text.Encoding]::UTF8.GetString($r.Bytes) -eq $text)
$r = Call POST '/clip' (Utf8 'no content type given')
Check 'push text without a type'     ($r.Status -eq 200 -and [System.Windows.Forms.Clipboard]::GetText() -eq 'no content type given')

$rtf = '{\rtf1\ansi\ansicpg1252\cocoartf2908' + "`n" + '{\fonttbl\f0\fnil\fcharset0 .SFUI-Regular;}' + "`n" + '\f0\fs34 \cf0 Hello from Notes' + "`n" + '\f0 \' + "`n" + '}'
$r = Call POST '/clip' (Utf8 $rtf) 'text/plain'
Check 'rich text is unwrapped to its words' ($r.Status -eq 200 -and [System.Windows.Forms.Clipboard]::GetText() -eq 'Hello from Notes') "got [$([System.Windows.Forms.Clipboard]::GetText())]"
Check 'rich text format also offered' ([System.Windows.Forms.Clipboard]::ContainsText([System.Windows.Forms.TextDataFormat]::Rtf))

# --- images ---
$png = MakeImage 320 200 ([System.Drawing.Imaging.ImageFormat]::Png)
$r = Call POST '/clip' $png 'image/png'
Check 'push PNG accepted'            ($r.Status -eq 200) "status $($r.Status) $([System.Text.Encoding]::UTF8.GetString($r.Bytes))"
$img = [System.Windows.Forms.Clipboard]::GetImage()
Check 'laptop clipboard holds image' ($img -and $img.Width -eq 320 -and $img.Height -eq 200) "got $($img.Width)x$($img.Height)"
Check 'PNG format also offered'      ([System.Windows.Forms.Clipboard]::ContainsData('PNG'))
$r = Call GET '/clip'
$back = if ($r.Bytes.Length) { [System.Drawing.Image]::FromStream((New-Object System.IO.MemoryStream (,$r.Bytes))) }
Check 'pull image as PNG'            ($r.Status -eq 200 -and $r.Kind -eq 'image' -and $r.Type -eq 'image/png' -and $back.Width -eq 320 -and $back.Height -eq 200)

$jpg = MakeImage 400 300 ([System.Drawing.Imaging.ImageFormat]::Jpeg) 6
$r = Call POST '/clip' $jpg   # no content type: detected from the bytes
$img = [System.Windows.Forms.Clipboard]::GetImage()
Check 'JPEG detected and rotated per EXIF' ($r.Status -eq 200 -and $img.Width -eq 300 -and $img.Height -eq 400) "status $($r.Status) got $($img.Width)x$($img.Height)"

$big = MakeImage 4032 3024 ([System.Drawing.Imaging.ImageFormat]::Jpeg)
$sw = [Diagnostics.Stopwatch]::StartNew(); $r = Call POST '/clip' $big 'image/jpeg'; $sw.Stop()
$img = [System.Windows.Forms.Clipboard]::GetImage()
Check "12 MP photo ($([math]::Round($big.Length/1KB)) KB) in $($sw.ElapsedMilliseconds) ms" ($r.Status -eq 200 -and $img.Width -eq 4032)

# --- one copied image file ---
$tmp = Join-Path $env:TEMP 'phone-clipboard-test.png'; [System.IO.File]::WriteAllBytes($tmp, $png)
Set-Clipboard -Path $tmp
$r = Call GET '/clip'
Check 'pull a copied image file'     ($r.Status -eq 200 -and $r.Kind -eq 'image' -and $r.Bytes.Length -eq $png.Length)
Set-Clipboard -Path "$env:WINDIR\win.ini"
$r = Call GET '/clip'
Check 'other copied files are not sent' ($r.Status -eq 204)
Remove-Item $tmp -Force

# --- refusals ---
$junk = New-Object byte[] 5000; (New-Object Random 1).NextBytes($junk)
Check 'binary junk is refused (415)' ((Call POST '/clip' $junk 'application/octet-stream').Status -eq 415)
Check 'broken image is refused'      ((Call POST '/clip' $junk 'image/png').Status -eq 415)
$huge = New-Object byte[] (41MB)
$r = Call POST '/clip' $huge 'text/plain'
Check 'over 40 MB is refused'        ($r.Status -eq 413 -or $r.Status -eq 0) "status $($r.Status)"
Check 'still alive afterwards'       ((Call GET '/health').Status -eq 200)

if ($before) { Set-Clipboard -Value $before } else { [System.Windows.Forms.Clipboard]::Clear() }
Start-Sleep 2
$p = Get-CimInstance Win32_PerfRawData_PerfProc_Process | Where-Object Name -eq 'PhoneClipboard'
"memory now: private working set $([math]::Round($p.WorkingSetPrivate/1MB,1)) MB, private bytes $([math]::Round($p.PrivateBytes/1MB,1)) MB"
if ($script:fail) { "$($script:fail) FAILED"; exit 1 } else { 'ALL PASSED' }
