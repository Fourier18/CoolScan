# Rebuilds the Windows shell icon cache and re-creates the CoolScan Start menu shortcut so the real icon shows.
# Run via refresh-icons.cmd (explorer.exe launches it, so it sees the real AppData, not the Claude MSIX copy).
$log = Join-Path $PSScriptRoot 'refresh-result.txt'
$out = New-Object System.Collections.ArrayList
function L($m) { [void]$out.Add($m) }
try {
  $exe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
  $lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\CoolScan.lnk'
  Remove-Item $lnk -ErrorAction SilentlyContinue
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
  $s.TargetPath = $exe; $s.WorkingDirectory = Split-Path $exe; $s.IconLocation = "$exe,0"
  $s.Description = 'Heat-guarded Microsoft Defender scans'; $s.Save()
  L "shortcut recreated: $(Test-Path $lnk)"
  Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
  Start-Sleep 2
  $dir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
  Get-ChildItem $dir -Filter 'iconcache*' -Force -ErrorAction SilentlyContinue | % { try { Remove-Item $_.FullName -Force -ErrorAction Stop; L "deleted $($_.Name)" } catch { L "FAILED $($_.Name): $($_.Exception.Message)" } }
  Get-ChildItem $dir -Filter 'thumbcache*' -Force -ErrorAction SilentlyContinue | % { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
  Start-Process explorer.exe
  Start-Sleep 3
  & ie4uinit.exe -show
  L "explorer restarted, ie4uinit -show run"
} catch { L "ERROR: $($_.Exception.Message)"; if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe } }
$out | Set-Content $log -Encoding UTF8
