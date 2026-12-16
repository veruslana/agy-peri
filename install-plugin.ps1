<#
.SYNOPSIS
  Install or update Peri into ~/.gemini/config/plugins/agy-peri/ for Antigravity.
#>
[CmdletBinding()]
param(
  [switch]$Launch
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$target = Join-Path $env:USERPROFILE ".gemini\config\plugins\agy-peri"

# Check Microsoft Edge WebView2 Runtime (built into Windows 11 and most Windows 10 machines)
$wv2Keys = @(
  "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
  "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
  "HKCU:\Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}"
)
$hasWv2 = $false
foreach ($k in $wv2Keys) {
  if (Test-Path $k) { $hasWv2 = $true; break }
}
if (-not $hasWv2) {
  Write-Warning "Microsoft Edge WebView2 Runtime was not detected."
  Write-Host "Please install it first: https://developer.microsoft.com/en-us/microsoft-edge/webview2/" -ForegroundColor Yellow
}

if (-not (Test-Path (Join-Path $root "bin\agy-peri.exe"))) {
  & (Join-Path $root "build.ps1")
}

Get-Process -Name "agy-peri" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 180

New-Item -ItemType Directory -Force -Path $target | Out-Null

foreach ($item in @("plugin.json", "hooks.json", "README.md")) {
  $srcItem = Join-Path $root $item
  if (Test-Path $srcItem) {
    Copy-Item -Path $srcItem -Destination (Join-Path $target $item) -Force
  }
}

foreach ($dir in @("assets", "bin", "ui", "skins", "locales")) {
  $srcDir = Join-Path $root $dir
  if (Test-Path $srcDir) {
    $dst = Join-Path $target $dir
    if (Test-Path $dst) { Remove-Item -Recurse -Force $dst }
    Copy-Item -Path $srcDir -Destination $dst -Recurse -Force
  }
}

Write-Host "[Peri] Installed Antigravity plugin to: $target" -ForegroundColor Green

if ($Launch) {
  $exePath = Join-Path $target "bin\agy-peri.exe"
  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
    CommandLine = "`"$exePath`" --show"
    CurrentDirectory = $target
  } | Out-Null
  Write-Host "[Peri] Launched Peri overlay." -ForegroundColor Cyan
}
