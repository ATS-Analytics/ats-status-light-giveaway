@echo off
rem Installs ATS Status Light (the PC app for this Neo Trinkey status light) for the current Windows user.
rem It opens an install window. Details are in ATSStatusLight-installer\README.txt on this drive.
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -WindowStyle Hidden -File "%~dp0ATSStatusLight-installer\Install-ATSStatusLight.ps1"
if errorlevel 1 powershell.exe -NoProfile -WindowStyle Hidden -Command "Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show('The ATS Status Light installer could not start. PowerShell scripts may be blocked on this PC, so ask your IT team. Details are in ATSStatusLight-installer\README.txt on the Trinkey drive.', 'ATS Status Light', 'OK', 'Error')"
