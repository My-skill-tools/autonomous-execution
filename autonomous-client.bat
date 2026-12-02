@echo off
setlocal
chcp 65001 >nul

set "SCRIPT=%~dp0scripts\client-menu.ps1"
set "ARG=%~1"
if "%ARG%"=="--status" set "ARG=status"
if "%ARG%"=="--fix" set "ARG=fix"
if "%ARG%"=="--uninstall" set "ARG=uninstall"
if "%ARG%"=="--test" set "ARG=test"

if not exist "%SCRIPT%" (
    echo [ERROR] Missing file: %SCRIPT%
    pause
    exit /b 1
)

where powershell >nul 2>nul
if errorlevel 1 (
    echo [ERROR] PowerShell not found.
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %ARG%
if errorlevel 1 pause
