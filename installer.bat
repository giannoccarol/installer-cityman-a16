@echo off
rem LineageOS installer for the Lumia 950 XL (cityman) and the Lumia 950 (talkman).
rem Starts installer.ps1. Options are passed through, for example:
rem   installer.bat -Mode Update -Rom D:\lineage-23.2-20261030-UNOFFICIAL-cityman.zip
rem   installer.bat -Device talkman -Mode Full -PrepareOnly
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0installer.ps1" %*
set "rc=%errorlevel%"
echo.
pause
exit /b %rc%
