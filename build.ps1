<#
.SYNOPSIS
  Build Peri (agy-peri.exe & agy-peri-hook.exe) using Windows built-in .NET Framework 4.x csc.exe.
  Zero external SDKs required (no Rust, Node.js, Python, or Visual Studio needed).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$binDir = Join-Path $root "bin"
$vendorDir = Join-Path $root "vendor\webview2"
$nupkg = Join-Path $vendorDir "webview2.nupkg"

New-Item -ItemType Directory -Force -Path $binDir, $vendorDir | Out-Null

# 1. Locate built-in csc.exe (supports non-C: Windows installs)
$fwDir = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319"
$csc = Join-Path $fwDir "csc.exe"
if (-not (Test-Path $csc)) {
  throw "Could not find built-in .NET Framework csc.exe at $csc"
}

# 2. Ensure Microsoft.Web.WebView2 DLLs are present
$coreDll = Join-Path $binDir "Microsoft.Web.WebView2.Core.dll"
$wpfDll  = Join-Path $binDir "Microsoft.Web.WebView2.Wpf.dll"
$loader  = Join-Path $binDir "WebView2Loader.dll"

if (-not ((Test-Path $coreDll) -and (Test-Path $wpfDll) -and (Test-Path $loader))) {
  if (-not (Test-Path $nupkg)) {
    Write-Host "[Peri] Downloading official Microsoft.Web.WebView2 NuGet package..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2" -OutFile $nupkg -UseBasicParsing
  }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead($nupkg)
  try {
    $map = @{
      "lib/net462/Microsoft.Web.WebView2.Core.dll" = $coreDll
      "lib/net462/Microsoft.Web.WebView2.Wpf.dll"  = $wpfDll
      "runtimes/win-x64/native/WebView2Loader.dll" = $loader
    }
    foreach ($kv in $map.GetEnumerator()) {
      $entry = $zip.GetEntry($kv.Key)
      if (-not $entry) { throw "Missing $($kv.Key) in WebView2 package." }
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $kv.Value, $true)
    }
  } finally {
    $zip.Dispose()
  }
}

# 3. Stop running Peri instance if rebuilding in-place
Get-Process -Name "agy-peri" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 180

$sharedCs = "$root\src\shared\PeriConstants.cs"

# 4. Compile hook bridge (console exe for stdin/stdout hook contract)
Write-Host "[Peri] Compiling bin\agy-peri-hook.exe..." -ForegroundColor Cyan
$hookArgs = @(
  "/nologo",
  "/utf8output",
  "/codepage:65001",
  "/optimize+",
  "/platform:x64",
  "/target:exe",
  "/out:$binDir\agy-peri-hook.exe",
  "/r:System.dll",
  "/r:System.Core.dll",
  "/r:System.Web.Extensions.dll",
  $sharedCs,
  "$root\src\hook\HookBridge.cs"
)
& $csc @hookArgs
if ($LASTEXITCODE -ne 0) { throw "Failed to compile agy-peri-hook.exe" }

# 5. Compile WPF transparent WebView2 overlay host (winexe = zero console window)
Write-Host "[Peri] Compiling bin\agy-peri.exe..." -ForegroundColor Cyan
$wpfRefDir = Join-Path $fwDir "WPF"
$hostArgs = @(
  "/nologo",
  "/utf8output",
  "/codepage:65001",
  "/optimize+",
  "/platform:x64",
  "/target:winexe",
  "/out:$binDir\agy-peri.exe",
  "/r:System.dll",
  "/r:System.Core.dll",
  "/r:System.Drawing.dll",
  "/r:System.Windows.Forms.dll",
  "/r:System.Web.Extensions.dll",
  "/r:System.Xaml.dll",
  "/r:$wpfRefDir\PresentationCore.dll",
  "/r:$wpfRefDir\PresentationFramework.dll",
  "/r:$wpfRefDir\WindowsBase.dll",
  "/r:$coreDll",
  "/r:$wpfDll",
  $sharedCs,
  "$root\src\host\Program.cs"
)
& $csc @hostArgs
if ($LASTEXITCODE -ne 0) { throw "Failed to compile agy-peri.exe" }

Write-Host "[Peri] Build complete!" -ForegroundColor Green
Get-ChildItem $binDir | Select-Object Name, Length | Format-Table -AutoSize
