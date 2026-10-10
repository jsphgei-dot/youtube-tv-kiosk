@echo off
rem Prints the kiosk troubleshooting log. Bypasses the PowerShell execution
rem policy for this one script only (process scope, nothing saved).
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0youtube-tv-adlog.ps1" %*
