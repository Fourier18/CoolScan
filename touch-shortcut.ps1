# Re-saves the CoolScan Start menu shortcut so Windows re-indexes the app and Start search re-fetches its icon.
$log = Join-Path $PSScriptRoot 'touch-result.txt'
$exe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
$lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\CoolScan.lnk'
Remove-Item $lnk -ErrorAction SilentlyContinue
Start-Sleep 2
$s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$s.TargetPath = $exe; $s.WorkingDirectory = Split-Path $exe; $s.IconLocation = "$exe,0"
$s.Description = 'Heat-guarded Microsoft Defender scans'; $s.Save()
"recreated $(Get-Date -f HH:mm:ss): $(Test-Path $lnk)" | Set-Content $log -Encoding UTF8
