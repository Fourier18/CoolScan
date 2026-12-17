@echo off
rem Rebuilds the shell icon cache. Launch via explorer.exe so it uses the real AppData.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0refresh-icons.ps1"
