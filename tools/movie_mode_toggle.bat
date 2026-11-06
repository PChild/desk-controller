@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0ensure_movie_mode_agent.ps1"
if errorlevel 1 exit /b %errorlevel%
curl.exe -s http://desk.local/api/movie >nul 2>&1
