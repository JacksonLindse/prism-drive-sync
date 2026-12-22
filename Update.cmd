@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup.ps1" -Mode Update %*
if errorlevel 1 echo Update stopped. Your world and private sync state were left in place.
pause
