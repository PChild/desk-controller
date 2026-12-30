@echo off
curl.exe -s --max-time 10 http://desk.local/api/stow >nul 2>&1
timeout /t 2 /nobreak >nul
rundll32.exe powrprof.dll,SetSuspendState 0,0,0
