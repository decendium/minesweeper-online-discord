@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0MinesweeperPresence.ps1" %*
if errorlevel 1 pause
