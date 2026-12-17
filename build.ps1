# Builds and signs bin\TestBench.exe with the in-box C# compiler, signed with the same local certificate as CoolScan.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$bin = Join-Path $root 'bin'; New-Item -ItemType Directory -Force $bin | Out-Null
if (-not (Test-Path "$root\src\TestBench.ico")) { & "$root\make-icon.ps1" }
& $csc /nologo /target:winexe /optimize+ /warn:4 /win32manifest:"$root\src\app.manifest" /win32icon:"$root\src\TestBench.ico" `
  /reference:System.Windows.Forms.dll /out:"$bin\TestBench.exe" "$root\src\TestBench.cs"
if ($LASTEXITCODE -ne 0) { throw "compile failed ($LASTEXITCODE)" }
$cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.Subject -eq 'CN=CoolScan local signing' -and $_.NotAfter -gt (Get-Date) } | Select-Object -First 1
if (-not $cert) { throw 'Local signing certificate not found: run CoolScan\sign.ps1 once first.' }
$sig = Set-AuthenticodeSignature -FilePath "$bin\TestBench.exe" -Certificate $cert -HashAlgorithm SHA256
Write-Host "Built and signed: $($sig.Status)"
