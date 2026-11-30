@echo off
rem Double-click to create Desktop / Start menu shortcuts for Scripts Dashboard.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install.ps1" %*
pause
