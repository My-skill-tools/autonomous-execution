@echo off
setlocal
cd /d "%~dp0"

where node >nul 2>nul
if errorlevel 1 (
  echo [ERROR] Node.js not found. Please install Node.js 18+ first.
  echo Download: https://nodejs.org/
  pause
  exit /b 1
)

echo Starting Autonomous Execution client...
node server.js
if errorlevel 1 pause
