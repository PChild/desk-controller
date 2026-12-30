@echo off
setlocal
rem PowerShell 7 passes on module folders that break Windows PowerShell 5.1.
set "PSModulePath="
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0movie_mode\movie_mode_toggle.ps1"
exit /b %errorlevel%
