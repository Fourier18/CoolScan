# Installs the freshly built exe even if an older CoolScan is running: Windows allows renaming a running exe,
# so the old file is moved aside first. Run via deploy.cmd (explorer.exe) so it uses the real AppData.
$here = $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
$log  = Join-Path $here 'deploy-result.txt'
$o = New-Object System.Collections.ArrayList
try {
  if (Test-Path $dest) {
    $old = $dest + '.old' + (Get-Date -f HHmmss)
    Rename-Item $dest $old -ErrorAction Stop
    [void]$o.Add("renamed running/old exe to $old")
  }
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'install.ps1') 2>&1 | % { [void]$o.Add("$_") }
  $sig = Get-AuthenticodeSignature $dest
  [void]$o.Add("installed exe: $((Get-Item $dest).Length) bytes, signature $($sig.Status)")
} catch { [void]$o.Add("ERROR: $($_.Exception.Message)") }
$o | Set-Content $log -Encoding UTF8
