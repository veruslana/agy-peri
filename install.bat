@echo off
setlocal
echo [Peri] Building and installing Antigravity plugin...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-plugin.ps1" -Launch
if errorlevel 1 (
  echo.
  echo [Peri] Installation failed. Please review the message above.
  pause
  exit /b 1
)
echo.
echo [Peri] Done! Look at the bottom-right corner of your screen.
timeout /t 3 >nul
