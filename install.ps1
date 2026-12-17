# Installs Test Bench for this user: app files to %LOCALAPPDATA%\Programs\TestBench, a Start menu entry,
# and a Settings > Apps entry. Run through install.cmd (explorer.exe) so it writes to the real AppData.
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'Programs\TestBench'
$log = Join-Path $src 'install-result.txt'
try {
  if (-not (Test-Path "$src\bin\TestBench.exe")) { throw 'bin\TestBench.exe not found: run build.ps1 first.' }
  New-Item -ItemType Directory -Force $dest | Out-Null
  # replace app files; runs and settings live in %LOCALAPPDATA%\TestBench and are never touched
  foreach ($d in 'lib', 'packs', 'ui') { if (Test-Path "$dest\$d") { Remove-Item "$dest\$d" -Recurse -Force }; Copy-Item "$src\$d" "$dest\$d" -Recurse }
  Copy-Item "$src\server.ps1" $dest -Force
  $exe = Join-Path $dest 'TestBench.exe'
  if (Test-Path $exe) { try { Remove-Item $exe -Force } catch { Rename-Item $exe ("TestBench.old" + (Get-Date -f HHmmss)) } }
  Copy-Item "$src\bin\TestBench.exe" $exe -Force

  # Start menu entry; recreated each time so Start search re-reads the icon (CoolScan lesson, 2026-12-17)
  $lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Test Bench.lnk'
  Remove-Item $lnk -ErrorAction SilentlyContinue
  Get-ChildItem "$env:LOCALAPPDATA\Packages\Microsoft.Windows.Search_cw5n1h2txyewy\LocalState\AppIconCache\*" -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*TestBench*' } | Remove-Item -Force -ErrorAction SilentlyContinue
  Start-Sleep 1
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
  $s.TargetPath = $exe; $s.WorkingDirectory = $dest; $s.IconLocation = "$exe,0"; $s.Description = 'Walk-through tests with evidence, for CoolScan and other apps'; $s.Save()

  $un = Join-Path $dest 'uninstall.ps1'
  @"
Remove-Item '$lnk' -ErrorAction SilentlyContinue
Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\TestBench' -ErrorAction SilentlyContinue
Start-Process cmd.exe -ArgumentList '/c timeout 2 >nul & rmdir /s /q "$dest"' -WindowStyle Hidden
"@ | Set-Content $un -Encoding UTF8
  $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\TestBench'
  New-Item $k -Force | Out-Null
  Set-ItemProperty $k DisplayName 'Test Bench'; Set-ItemProperty $k DisplayIcon $exe; Set-ItemProperty $k InstallLocation $dest
  Set-ItemProperty $k Publisher 'Local build'; Set-ItemProperty $k UninstallString "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$un`""
  Set-ItemProperty $k NoModify 1 -Type DWord; Set-ItemProperty $k NoRepair 1 -Type DWord
  "installed $(Get-Date -f 'yyyy-MM-dd HH:mm:ss') to $dest; shortcut: $(Test-Path $lnk); exe signature: $((Get-AuthenticodeSignature $exe).Status)" | Set-Content $log -Encoding UTF8
}
catch { "FAILED $(Get-Date -f HH:mm:ss): $($_.Exception.Message)" | Set-Content $log -Encoding UTF8 }
