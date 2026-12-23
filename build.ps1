# Builds bin\PhoneClipboard.exe with the C# compiler that ships with Windows. No downloads.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$fw = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319'
New-Item -ItemType Directory -Force "$root\bin" | Out-Null
& "$fw\csc.exe" /nologo /target:winexe /optimize+ /platform:x64 /warn:4 `
    "/out:$root\bin\PhoneClipboard.exe" `
    /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll `
    "/r:$fw\WPF\PresentationCore.dll" "/r:$fw\WPF\WindowsBase.dll" /r:System.Xaml.dll `
    "$root\src\Program.cs"
if ($LASTEXITCODE -ne 0) { throw "build failed" }
@'
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <startup><supportedRuntime version="v4.0" sku=".NETFramework,Version=v4.8" /></startup>
  <runtime>
    <gcConcurrent enabled="false" />
    <gcServer enabled="false" />
  </runtime>
</configuration>
'@ | Set-Content "$root\bin\PhoneClipboard.exe.config" -Encoding utf8
Get-Item "$root\bin\PhoneClipboard.exe" | Select-Object Name, Length
