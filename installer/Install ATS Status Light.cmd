@echo off
rem Installs ATS Status Light (the PC app for this Neo Trinkey status light) for the current Windows user.
rem Details are in ATSStatusLight-installer\README.txt on this drive.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0ATSStatusLight-installer\Install-ATSStatusLight.ps1"
echo.
pause
