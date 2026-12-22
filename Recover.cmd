@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup.ps1" -Mode Recover
if errorlevel 1 echo Setup or sync stopped. Check the messages above before playing.
pause
