@echo off
rem File Copier - double-click to start it.
rem Each time, this makes (or refreshes) the File Copier shortcut in this folder and in the Start menu,
rem then starts File Copier from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start File Copier without a console window.
rem The execution-policy bypass applies to File Copier's own run only; no Windows settings are changed.
rem If File Copier doesn't open, run   "File Copier.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0File-Copier.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-FileCopierShortcut.ps1" -Launch
if errorlevel 1 pause
