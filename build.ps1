# Compiles CoolScan with the C# compiler that ships with Windows (.NET Framework 4).
# No SDK, no downloads. Output: bin\CoolScan.exe
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$csc  = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$bin  = Join-Path $root 'bin'
New-Item -ItemType Directory -Force $bin | Out-Null

& $csc /nologo /target:winexe /optimize+ /warn:4 `
  /win32manifest:"$root\src\app.manifest" `
  /win32icon:"$root\src\CoolScan.ico" `
  /reference:System.Windows.Forms.dll /reference:System.Drawing.dll `
  /out:"$bin\CoolScan.exe" "$root\src\CoolScan.cs"
if ($LASTEXITCODE -ne 0) { throw "compile failed ($LASTEXITCODE)" }
Write-Host "Built $bin\CoolScan.exe"
