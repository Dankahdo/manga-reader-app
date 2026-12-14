@echo off
rem Starts CBZ Ripper and opens it in the browser. Ctrl+C or closing the window stops it.
rem PORT and CBZ_OUT are passed on to server.js if they are set.
setlocal
title CBZ Ripper
cd /d "%~dp0"
if not defined PORT set "PORT=4317"

where node >nul 2>nul
if errorlevel 1 (
  echo Node.js was not found. Install version 22.2 or newer from https://nodejs.org
  pause
  exit /b 1
)

rem Give the server a moment to start before the page loads.
start "" /b cmd /c "ping -n 3 127.0.0.1 >nul & start http://localhost:%PORT%"

node server.js
rem Keep the window open so a startup error can be read.
if errorlevel 1 pause
