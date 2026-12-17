@echo off
rem Runs install.ps1 and writes the result next to it. Launch via explorer.exe so files land in the real AppData.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" > "%~dp0install-result.txt" 2>&1
powershell -NoProfile -Command "foreach($p in \"$env:APPDATA\Microsoft\Windows\Start Menu\Programs\CoolScan.lnk\",\"$([Environment]::GetFolderPath('Desktop'))\CoolScan.lnk\",\"$env:LOCALAPPDATA\Programs\CoolScan\CoolScan.exe\"){ \"$p : \" + (Test-Path $p) }" >> "%~dp0install-result.txt" 2>&1
