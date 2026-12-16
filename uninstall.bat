@echo off
setlocal
echo [Peri] Uninstalling Antigravity plugin...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall-plugin.ps1"
if errorlevel 1 (
  echo.
  echo [Peri] Uninstall failed. Please review the message above.
  pause
  exit /b 1
)
echo.
echo [Peri] Uninstalled cleanly.
timeout /t 2 >nul
