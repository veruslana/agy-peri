<#
.SYNOPSIS
  Automated verification suite for Peri (agy-peri).
  Validates hook protojson contracts, UTF-8 Chinese preservation, update_steps/update_focus parsing,
  transcript Markdown snippet extraction, malformed-input fail-open safety, and JSON asset validity.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$hookExe = Join-Path $root "bin\agy-peri-hook.exe"

if (-not (Test-Path $hookExe)) {
  throw "bin\agy-peri-hook.exe not found. Run .\build.ps1 first."
}

$passed = 0
$failed = 0

function Assert-True([string]$name, [bool]$cond, [string]$detail = "") {
  if ($cond) {
    $script:passed++
    Write-Host "  [PASS] $name" -ForegroundColor Green
  } else {
    $script:failed++
    Write-Host "  [FAIL] $name $detail" -ForegroundColor Red
  }
}

function Invoke-HookDryRun([string]$jsonPayload) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $hookExe
  $psi.Arguments = "--dry-run"
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

  $p = [System.Diagnostics.Process]::Start($psi)
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($jsonPayload)
  $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
  $p.StandardInput.BaseStream.Flush()
  $p.StandardInput.Close()

  $stdout = $p.StandardOutput.ReadToEnd()
  $stderr = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return @{ ExitCode = $p.ExitCode; Stdout = $stdout; Stderr = $stderr }
}

Write-Host "[Peri Tests] Running manifest, locale & skin JSON checks..." -ForegroundColor Cyan

# 1. Validate all JSON files parse cleanly
$jsonFiles = @(
  "plugin.json", "hooks.json",
  "locales\zh-CN.json", "locales\en.json",
  "skins\peri-obsidian\skin.json", "skins\peri-aurora\skin.json", "skins\peri-mascot\skin.json"
)
foreach ($jf in $jsonFiles) {
  $full = Join-Path $root $jf
  try {
    $null = Get-Content $full -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True "Valid JSON: $jf" $true
  } catch {
    Assert-True "Valid JSON: $jf" $false $_.Exception.Message
  }
}

Write-Host "[Peri Tests] Running HookBridge contract & UTF-8 tests..." -ForegroundColor Cyan

# 2. PreInvocation contract + UTF-8 Chinese preservation
$r1 = Invoke-HookDryRun '{"hookEventName":"PreInvocation","conversationId":"c1","invocationNum":0,"lastUserInput":"中文测试：不乱码！"}'
Assert-True "PreInvocation exits 0" ($r1.ExitCode -eq 0)
Assert-True "PreInvocation stdout is {}" ($r1.Stdout -eq "{}")
$ev1 = $r1.Stderr | ConvertFrom-Json
Assert-True "UTF-8 Chinese preserved cleanly" ($ev1.lastUserInput -eq "中文测试：不乱码！") "got '$($ev1.lastUserInput)'"

# 3. PreToolUse contract + update_steps extraction
$r2 = Invoke-HookDryRun '{"hookEventName":"PreToolUse","conversationId":"c1","toolCall":{"name":"update_steps","args":{"steps":[{"title":"Step A","status":"done"},{"title":"Build UI","status":"in_progress"},{"title":"Ship","status":"pending"}]}}}'
Assert-True "PreToolUse stdout allows tool" ($r2.Stdout -eq '{"decision":"allow"}')
$ev2 = $r2.Stderr | ConvertFrom-Json
Assert-True "update_steps counts done/total" ($ev2.stepsDone -eq 1 -and $ev2.stepsTotal -eq 3)
Assert-True "update_steps captures currentStep" ($ev2.currentStep -eq "Build UI")

# 4. Stop contract + transcript Markdown snippet extraction
$tmpTranscript = Join-Path $env:TEMP ("peri_test_transcript_" + [Guid]::NewGuid().ToString("N") + ".jsonl")
$tLines = @(
  '{"type":"USER_INPUT","content":"hello"}',
  '{"type":"PLANNER_RESPONSE","content":"**修复完成！** 已更新 [app.js](file:///x) 并通过 `build.ps1` 验证。"}'
)
[System.IO.File]::WriteAllLines($tmpTranscript, $tLines, (New-Object System.Text.UTF8Encoding($false)))
try {
  $escapedPath = $tmpTranscript.Replace('\', '\\')
  $r3 = Invoke-HookDryRun ('{"hookEventName":"Stop","conversationId":"c1","terminationReason":"NO_TOOL_CALL","fullyIdle":true,"transcriptPath":"' + $escapedPath + '"}')
  Assert-True "Stop stdout permits stop" ($r3.Stdout -eq '{"decision":"stop"}')
  $ev3 = $r3.Stderr | ConvertFrom-Json
  Assert-True "Transcript snippet strips markdown" ($ev3.responsePreview -match "修复完成！" -and $ev3.responsePreview -notmatch '\*\*|file:///') "got '$($ev3.responsePreview)'"
} finally {
  Remove-Item $tmpTranscript -Force -ErrorAction SilentlyContinue
}

# 5. Malformed JSON must fail open cleanly (exit 0 + valid {})
$r4 = Invoke-HookDryRun '{not valid json'
Assert-True "Malformed JSON fails open with exit 0" ($r4.ExitCode -eq 0 -and $r4.Stdout -eq "{}")

Write-Host ""
Write-Host "[Peri Tests] Passed: $passed, Failed: $failed" -ForegroundColor $(if ($failed -eq 0) { "Green" } else { "Red" })
if ($failed -gt 0) { exit 1 }
