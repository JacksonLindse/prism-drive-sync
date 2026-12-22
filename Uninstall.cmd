@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup.ps1" -Mode Uninstall %*
if errorlevel 1 echo Uninstall stopped. Review the message above before continuing.
pause
