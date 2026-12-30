@echo off
setlocal
rem PowerShell 7 passes on module folders that break Windows PowerShell 5.1.
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0movie_mode\install_movie_mode_agent.ps1"
pause
