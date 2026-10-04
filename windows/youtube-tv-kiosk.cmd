@echo off
rem Steam shortcut target for the YouTube TV kiosk. Bypasses the PowerShell
rem execution policy for this one script only (process scope, nothing saved).
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0youtube-tv-kiosk.ps1" %*
