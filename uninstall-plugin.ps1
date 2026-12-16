<#
.SYNOPSIS
  Stop Peri and remove the installed Antigravity plugin from ~/.gemini/config/plugins/agy-peri/.
#>
[CmdletBinding()]
param(
  [switch]$PurgeConfig
)

$ErrorActionPreference = "Stop"
$target = Join-Path $env:USERPROFILE ".gemini\config\plugins\agy-peri"

Get-Process -Name "agy-peri" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 200

# Remove optional Windows startup registry entry if enabled
$runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
if (Get-ItemProperty -Path $runKey -Name "AgyPeri" -ErrorAction SilentlyContinue) {
  Remove-ItemProperty -Path $runKey -Name "AgyPeri" -ErrorAction SilentlyContinue
  Write-Host "[Peri] Removed Windows startup entry." -ForegroundColor Yellow
}

if (Test-Path $target) {
  Remove-Item -Recurse -Force $target
  Write-Host "[Peri] Removed Antigravity plugin: $target" -ForegroundColor Green
} else {
  Write-Host "[Peri] Plugin directory not found (already uninstalled)." -ForegroundColor Yellow
}

if ($PurgeConfig) {
  $dataDir = Join-Path $env:LOCALAPPDATA "AgyPeri"
  if (Test-Path $dataDir) {
    Remove-Item -Recurse -Force $dataDir
    Write-Host "[Peri] Cleared local user config: $dataDir" -ForegroundColor Green
  }
}
