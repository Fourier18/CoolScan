# Installs CoolScan for the current user (no admin needed to install; the app itself asks for admin when it runs).
# - Copies bin\CoolScan.exe (and the scan-progress file, if present) to %LOCALAPPDATA%\Programs\CoolScan
# - Adds Start Menu and Desktop shortcuts
# - Registers an entry in Settings > Apps so it can be uninstalled
$ErrorActionPreference = 'Stop'
$src  = Join-Path $PSScriptRoot 'bin'
$dest = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan'
$exe  = Join-Path $dest 'CoolScan.exe'

if (-not (Test-Path (Join-Path $src 'CoolScan.exe'))) { throw 'bin\CoolScan.exe not found. Run build.ps1 and sign.ps1 first.' }
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $src 'CoolScan.exe') $exe -Force
$state = Join-Path $src 'coolscan-state.txt'
if ((Test-Path $state) -and -not (Test-Path (Join-Path $dest 'coolscan-state.txt'))) { Copy-Item $state $dest }

$sh = New-Object -ComObject WScript.Shell
$links = @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\CoolScan.lnk')
)
foreach ($l in $links) {
  $s = $sh.CreateShortcut($l)
  $s.TargetPath = $exe; $s.WorkingDirectory = $dest; $s.IconLocation = "$exe,0"
  $s.Description = 'Heat-guarded Microsoft Defender scans'
  $s.Save()
}

# Uninstall script + Settings > Apps entry
$unPs = Join-Path $dest 'uninstall.ps1'
@"
Remove-Item '$($links[0])','$($links[1])' -ErrorAction SilentlyContinue
Remove-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\CoolScan' -ErrorAction SilentlyContinue
Start-Process cmd.exe -ArgumentList '/c timeout 2 >nul & rmdir /s /q "$dest"' -WindowStyle Hidden
"@ | Set-Content $unPs -Encoding UTF8

$k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\CoolScan'
New-Item $k -Force | Out-Null
Set-ItemProperty $k DisplayName 'CoolScan'
Set-ItemProperty $k DisplayIcon $exe
Set-ItemProperty $k InstallLocation $dest
Set-ItemProperty $k Publisher 'Local build'
Set-ItemProperty $k UninstallString "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$unPs`""
Set-ItemProperty $k NoModify 1 -Type DWord
Set-ItemProperty $k NoRepair 1 -Type DWord

Write-Host "Installed to $dest"
