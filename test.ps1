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

# 1b. Verify every sprite sheet referenced by peri-mascot exists and each of the 6 states has a distinct sheet
$mascotManifest = Get-Content (Join-Path $root "skins\peri-mascot\skin.json") -Raw -Encoding UTF8 | ConvertFrom-Json
$seenSheets = @{}
foreach ($stName in @("idle", "thinking", "working", "done", "waiting", "error")) {
  $entry = $mascotManifest.states.$stName
  $sheetFile = if ($entry -and $entry.sheet) { $entry.sheet } else { "" }
  $sheetPath = Join-Path (Join-Path $root "skins\peri-mascot") $sheetFile
  Assert-True "peri-mascot state '$stName' sprite exists ($sheetFile)" ($sheetFile.Length -gt 0 -and (Test-Path $sheetPath) -and (Get-Item $sheetPath).Length -gt 1024)
  if ($sheetFile) { $seenSheets[$sheetFile] = $true }
}
Assert-True "peri-mascot has 6 distinct state sprites" ($seenSheets.Count -eq 6) "got $($seenSheets.Count)"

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

# 4. Stop contract + transcript Markdown snippet extraction + async subagent/bg-task tracking
$tmpTranscript = Join-Path $env:TEMP ("peri_test_transcript_" + [Guid]::NewGuid().ToString("N") + ".jsonl")
$subId1 = "11111111-2222-3333-4444-555555555555"
$subId2 = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
$tLines = @(
  '{"type":"USER_INPUT","content":"hello"}',
  '{"type":"PLANNER_RESPONSE","content":"Launching subagents and background build","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm run dev","IsDaemon":"true"}}]}',
  '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-daemon"}',
  '{"type":"PLANNER_RESPONSE","content":"Running tests","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm test"}}]}',
  '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-1"}',
  '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-2"}',
  ('{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\n{\n  \"conversationId\": \"' + $subId1 + '\"\n}"}')
  ('{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\n{\n  \"conversationId\": \"' + $subId2 + '\"\n}"}')
  '{"type":"SYSTEM_MESSAGE","content":"[Message] sender=c1/task-1 content=Task id \"c1/task-1\" finished with result: ok"}',
  ('{"type":"SYSTEM_MESSAGE","content":"[Message] sender=' + $subId1 + ' content=done"}'),
  '{"type":"PLANNER_RESPONSE","content":"**修复完成！** 已更新 [app.js](file:///x) 并通过 `build.ps1` 验证。"}'
)
[System.IO.File]::WriteAllLines($tmpTranscript, $tLines, (New-Object System.Text.UTF8Encoding($false)))
try {
  $escapedPath = $tmpTranscript.Replace('\', '\\')
  $r3 = Invoke-HookDryRun ('{"hookEventName":"Stop","conversationId":"c1","terminationReason":"NO_TOOL_CALL","fullyIdle":false,"continuationActive":true,"transcriptPath":"' + $escapedPath + '"}')
  Assert-True "Stop stdout permits stop" ($r3.Stdout -eq '{"decision":"stop"}')
  $ev3 = $r3.Stderr | ConvertFrom-Json
  Assert-True "Transcript snippet strips markdown" ($ev3.responsePreview -match "修复完成！" -and $ev3.responsePreview -notmatch '\*\*|file:///') "got '$($ev3.responsePreview)'"
  Assert-True "Stop forwards fullyIdle=false and continuationActive=true" ($ev3.fullyIdle -eq $false -and $ev3.continuationActive -eq $true) "got '$($r3.Stderr)'"
  Assert-True "Transcript extracts spawnedChildren (2)" ($ev3.spawnedChildren.Count -eq 2 -and ($ev3.spawnedChildren -contains $subId1) -and ($ev3.spawnedChildren -contains $subId2)) "got '$($r3.Stderr)'"
  Assert-True "Transcript extracts completedChildren (subId1 only)" ($ev3.completedChildren.Count -eq 1 -and ($ev3.completedChildren -contains $subId1)) "got '$($r3.Stderr)'"
  Assert-True "Transcript counts unfinished non-daemon bg tasks (1)" ($ev3.activeBgTaskCount -eq 1) "got '$($ev3.activeBgTaskCount)'"
  Assert-True "Dry-run never leaks LS credentials" ($null -eq $ev3._lsAddr -and $null -eq $ev3._lsToken) "leaked LS creds in dry-run"
} finally {
  Remove-Item $tmpTranscript -Force -ErrorAction SilentlyContinue
}

# 4b. Server restart notice resets stale subagents and bg tasks in transcript scan
$tmpRestartTranscript = Join-Path $env:TEMP ("peri_test_restart_" + [Guid]::NewGuid().ToString("N") + ".jsonl")
[System.IO.File]::WriteAllLines($tmpRestartTranscript, @(
  '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-old"}',
  ('{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\n{\n  \"conversationId\": \"' + $subId1 + '\"}"}')
  '{"type":"SYSTEM_MESSAGE","content":"[Notice] All your subagents and background tasks have been stopped due to server restart."}'
), (New-Object System.Text.UTF8Encoding($false)))
try {
  $escapedRestart = $tmpRestartTranscript.Replace('\', '\\')
  $r3b = Invoke-HookDryRun ('{"hookEventName":"Stop","conversationId":"c1","fullyIdle":true,"transcriptPath":"' + $escapedRestart + '"}')
  $ev3b = $r3b.Stderr | ConvertFrom-Json
  Assert-True "Server restart clears stale bg tasks and children" ($ev3b.activeBgTaskCount -eq 0 -and ($null -eq $ev3b.spawnedChildren -or $ev3b.spawnedChildren.Count -eq 0)) "got '$($r3b.Stderr)'"
} finally {
  Remove-Item $tmpRestartTranscript -Force -ErrorAction SilentlyContinue
}

# 5. Malformed JSON must fail open cleanly (exit 0 + valid {})
$r4 = Invoke-HookDryRun '{not valid json'
Assert-True "Malformed JSON fails open with exit 0" ($r4.ExitCode -eq 0 -and $r4.Stdout -eq "{}")

Write-Host "[Peri Tests] Running remote SSH forwarder checks..." -ForegroundColor Cyan

# 6. Remote shell scripts must strictly use LF line endings (no CRLF)
foreach ($sf in @("remote\peri-remote-hook.sh", "remote\install-remote.sh", "remote\uninstall-remote.sh")) {
  $fullSh = Join-Path $root $sf
  $bytes = [System.IO.File]::ReadAllBytes($fullSh)
  $hasCr = $bytes -contains [byte]13
  Assert-True "LF-only line endings: $sf" (-not $hasCr)
}

# 7. Run peri-remote-hook.sh --dry-run end-to-end when POSIX sh is available (Git Bash / WSL / CI)
$shCandidates = @(
  (Get-Command "sh.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
  "C:\Program Files\Git\bin\sh.exe",
  "C:\Program Files\Git\usr\bin\sh.exe"
) | Where-Object { $_ -and (Test-Path $_) }
$shExe = $shCandidates | Select-Object -First 1

if ($shExe) {
  function Invoke-RemoteHookDryRun([string]$jsonPayload, [string]$hostTag = "remote-box") {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $shExe
    $scriptPosix = (Join-Path $root "remote\peri-remote-hook.sh").Replace('\', '/')
    $psi.Arguments = "`"$scriptPosix`" --dry-run"
    $psi.EnvironmentVariables["PERI_HOST_TAG"] = $hostTag
    # Force non-UTF8 cp1252 defaults to match English windows-latest GitHub Actions runners
    $psi.EnvironmentVariables["PYTHONIOENCODING"] = "cp1252"
    $psi.EnvironmentVariables["PYTHONUTF8"] = "0"
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $p = [System.Diagnostics.Process]::Start($psi)
    $inBytes = [System.Text.Encoding]::UTF8.GetBytes($jsonPayload)
    $p.StandardInput.BaseStream.Write($inBytes, 0, $inBytes.Length)
    $p.StandardInput.BaseStream.Flush()
    $p.StandardInput.Close()

    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return @{ ExitCode = $p.ExitCode; Stdout = $stdout; Stderr = $stderr }
  }

  $rr1 = Invoke-RemoteHookDryRun '{"hookEventName":"PreInvocation","conversationId":"r1","invocationNum":0,"lastUserInput":"远端中文测试"}' "gpu-node"
  Assert-True "Remote PreInvocation exits 0 & returns {}" ($rr1.ExitCode -eq 0 -and $rr1.Stdout -eq "{}")
  $rev1 = $rr1.Stderr | ConvertFrom-Json
  Assert-True "Remote injects host tag" ($rev1.host -eq "gpu-node") "got '$($rev1.host)'"
  Assert-True "Remote preserves UTF-8 Chinese" ($rev1.lastUserInput -eq "远端中文测试") "got '$($rev1.lastUserInput)'"

  $rr2 = Invoke-RemoteHookDryRun '{"hookEventName":"PreToolUse","conversationId":"r1","toolCall":{"name":"update_steps","args":{"steps":[{"title":"Compile","status":"done"},{"title":"Run eval","status":"in_progress"}]}}}' "gpu-node"
  Assert-True "Remote PreToolUse returns allow" ($rr2.ExitCode -eq 0 -and $rr2.Stdout -eq '{"decision":"allow"}')
  $rev2 = $rr2.Stderr | ConvertFrom-Json
  Assert-True "Remote parses update_steps" ($rev2.toolName -eq "update_steps" -and $rev2.stepsDone -eq 1 -and $rev2.stepsTotal -eq 2 -and $rev2.currentStep -eq "Run eval") "got '$($rr2.Stderr)'"

  $tmpRemoteTranscript = Join-Path $env:TEMP ("peri_remote_test_" + [Guid]::NewGuid().ToString("N") + ".jsonl")
  [System.IO.File]::WriteAllLines($tmpRemoteTranscript, @(
    '{"type":"USER_INPUT","content":"hi"}',
    '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: r1/task-9"}',
    '{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\n{\n  \"conversationId\": \"12345678-1234-1234-1234-123456789abc\"\n}"}',
    '{"type":"PLANNER_RESPONSE","content":"**远端训练完成**，结果写入 `metrics.json`。"}'
  ), (New-Object System.Text.UTF8Encoding($false)))
  try {
    $escapedRPath = $tmpRemoteTranscript.Replace('\', '\\')
    $rr3 = Invoke-RemoteHookDryRun ('{"hookEventName":"Stop","conversationId":"r1","fullyIdle":false,"continuationActive":true,"transcriptPath":"' + $escapedRPath + '"}') "gpu-node"
    Assert-True "Remote Stop returns stop" ($rr3.ExitCode -eq 0 -and $rr3.Stdout -eq '{"decision":"stop"}')
    $rev3 = $rr3.Stderr | ConvertFrom-Json
    Assert-True "Remote Stop extracts responsePreview" ($rev3.responsePreview -match "远端训练完成") "got '$($rr3.Stderr)'"
    Assert-True "Remote Stop preserves fullyIdle & continuationActive" ($rev3.fullyIdle -eq $false -and $rev3.continuationActive -eq $true) "got '$($rr3.Stderr)'"
    Assert-True "Remote Stop extracts spawnedChildren & activeBgTaskCount" ($rev3.spawnedChildren.Count -eq 1 -and $rev3.activeBgTaskCount -eq 1) "got '$($rr3.Stderr)'"
  } finally {
    Remove-Item $tmpRemoteTranscript -Force -ErrorAction SilentlyContinue
  }

  $rr4 = Invoke-RemoteHookDryRun '{bad json' "gpu-node"
  Assert-True "Remote malformed JSON fails open" ($rr4.ExitCode -eq 0 -and $rr4.Stdout -eq "{}")
} else {
  Write-Host "  [SKIP] POSIX sh not found on PATH; skipping remote shell execution test." -ForegroundColor Yellow
}

# 8. UI state-machine tests (Node.js): fullyIdle=false, subagent folding, reparenting, debounce, verifyIdle, cancel
$nodeExe = (Get-Command "node.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue)
if (-not $nodeExe -and (Test-Path "C:\Program Files\nodejs\node.exe")) {
  $nodeExe = "C:\Program Files\nodejs\node.exe"
}
if ($nodeExe) {
  Write-Host "[Peri Tests] Running UI state-machine tests via Node.js..." -ForegroundColor Cyan
  $tmpJsTest = Join-Path $env:TEMP ("peri_ui_test_" + [Guid]::NewGuid().ToString("N") + ".js")
  $appJsEsc = (Join-Path $root "ui\app.js").Replace('\', '\\')
  $jsCode = @"
const fs = require("fs");
const vm = require("vm");

function makeClassList() {
  const s = new Set();
  return {
    add: (...a) => a.forEach(x => s.add(x)),
    remove: (...a) => a.forEach(x => s.delete(x)),
    toggle: (x, f) => { if (f === undefined) { s.has(x) ? s.delete(x) : s.add(x); } else { f ? s.add(x) : s.delete(x); } },
    contains: (x) => s.has(x)
  };
}
function makeEl() {
  return {
    textContent: "",
    innerHTML: "",
    style: {},
    classList: makeClassList(),
    attributes: {},
    setAttribute(k, v) { this.attributes[k] = String(v); },
    getAttribute(k) { return this.attributes[k]; },
    addEventListener() {},
    appendChild() {},
    getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 40 }; },
    offsetWidth: 100
  };
}

const posted = [];
const elements = new Map();
const getEl = (id) => { if (!elements.has(id)) elements.set(id, makeEl()); return elements.get(id); };

let timers = [];
let nextTimerId = 1;
let fakeNow = 1000000;
const realDateNow = Date.now;
Date.now = () => fakeNow;

const sandbox = {
  __PERI_TEST__: true,
  console,
  Date,
  Math,
  Set,
  Map,
  Array,
  Object,
  Number,
  String,
  Boolean,
  RegExp,
  JSON,
  setTimeout(fn, ms) {
    const id = nextTimerId++;
    timers.push({ id, at: fakeNow + (ms || 0), fn, cleared: false });
    return id;
  },
  clearTimeout(id) {
    for (const t of timers) if (t.id === id) t.cleared = true;
  },
  setInterval() { return 999999; },
  clearInterval() {},
  requestAnimationFrame(fn) { fn(); },
  document: {
    getElementById: getEl,
    createElement: () => makeEl(),
    querySelectorAll: () => [],
    body: makeEl()
  },
  window: {
    addEventListener() {},
    removeEventListener() {},
    AudioContext: function() {
      this.currentTime = 0;
      this.state = "running";
      this.resume = () => {};
      this.destination = {};
      this.createOscillator = () => ({ type: "sine", frequency: { setValueAtTime() {} }, connect() {}, start() {}, stop() {} });
      this.createGain = () => ({ gain: { setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect() {} });
      sandbox.__chimeCount = (sandbox.__chimeCount || 0);
    },
    chrome: {
      webview: {
        postMessage(p) { posted.push(p); },
        addEventListener() {}
      }
    }
  }
};
sandbox.globalThis = sandbox;
// Track chimes via AudioContext oscillator start calls
let chimeCalls = 0;
sandbox.window.AudioContext = function() {
  this.currentTime = 0;
  this.state = "running";
  this.resume = () => {};
  this.destination = {};
  this.createOscillator = () => ({
    type: "sine",
    frequency: { setValueAtTime() {} },
    connect() {},
    start() { chimeCalls++; },
    stop() {}
  });
  this.createGain = () => ({ gain: { setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect() {} });
};

vm.createContext(sandbox);
vm.runInContext(fs.readFileSync("$appJsEsc", "utf8"), sandbox);
const api = sandbox.__PERI_TEST_API__;

function advance(ms) {
  fakeNow += ms;
  let ran = true;
  while (ran) {
    ran = false;
    timers.sort((a, b) => a.at - b.at);
    for (const t of timers) {
      if (!t.cleared && t.at <= fakeNow) {
        t.cleared = true;
        ran = true;
        t.fn();
        break;
      }
    }
  }
}

function assert(cond, msg) {
  if (!cond) {
    console.error("FAIL: " + msg);
    process.exit(1);
  }
}

// Case A: Stop with fullyIdle=false stays waiting_bg, no chime, preserves workStartMs on wakeup
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root-a", invocationNum: 0, lastUserInput: "Run tests" });
const startA = api.state.sessions.get("root-a").workStartMs;
advance(5000);
api.handleHookEvent({ hookEventName: "PreToolUse", conversationId: "root-a", toolName: "run_command", toolDetail: "npm test" });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root-a", fullyIdle: false, activeBgTaskCount: 1 });
assert(api.state.sessions.get("root-a").phase === "waiting_bg", "Case A: expected waiting_bg");
assert(chimeCalls === 0, "Case A: expected 0 chimes");
advance(10000);
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root-a", invocationNum: 0 });
assert(api.state.sessions.get("root-a").workStartMs === startA, "Case A: workStartMs must persist across bg wakeup");
assert(api.state.sessions.get("root-a").phase === "thinking", "Case A: woke up to thinking");

// Case B: Subagents folded under root; subagent Stop never triggers done or chime
api.handleHookEvent({ hookEventName: "PostToolUse", conversationId: "root-a", toolName: "invoke_subagent", spawnedChildren: ["sub-1", "sub-2"] });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root-a", fullyIdle: false });
api.handleHookEvent({ hookEventName: "PreToolUse", conversationId: "sub-1", parentConversationId: "root-a", rootConversationId: "root-a", toolName: "read_file", toolDetail: "Program.cs" });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "sub-1", parentConversationId: "root-a", rootConversationId: "root-a", fullyIdle: true });
assert(!api.state.sessions.has("sub-1"), "Case B: sub-1 must not be standalone session");
assert(api.state.sessions.get("root-a").phase === "waiting_bg", "Case B: root-a stays waiting_bg after sub-1 Stop");
assert(chimeCalls === 0, "Case B: sub-1 Stop must not chime");
assert(api.getActiveChildrenInfo(api.state.sessions.get("root-a")).count === 1, "Case B: sub-2 still active");

// Case C: Retroactive reparenting when child arrives before parent PostToolUse
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "sub-early", invocationNum: 0 });
assert(api.state.sessions.has("sub-early"), "Case C: initially standalone before link known");
api.handleHookEvent({ hookEventName: "PostToolUse", conversationId: "root-a", toolName: "invoke_subagent", spawnedChildren: ["sub-early"] });
assert(!api.state.sessions.has("sub-early"), "Case C: sub-early folded into root-a");
assert(api.resolveRootId("sub-early") === "root-a", "Case C: childToRoot mapped");

// Case D: 2s pending_done debounce cancels cleanly when wakeup arrives within grace window
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root-d", invocationNum: 0 });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root-d", fullyIdle: true });
assert(api.state.sessions.get("root-d").phase === "pending_done", "Case D: enters pending_done immediately");
assert(chimeCalls === 0, "Case D: no chime during grace");
advance(800);
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root-d", invocationNum: 0 });
advance(3000);
assert(api.state.sessions.get("root-d").phase === "thinking", "Case D: wakeup cancelled pending_done");
assert(chimeCalls === 0, "Case D: still 0 chimes after cancelled pending_done");

// Case E: verifyIdle rejects premature done when LS reports active child, then commits done once idle
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root-d", fullyIdle: true });
assert(api.state.sessions.get("root-d").phase === "pending_done", "Case E: pending_done started");
advance(2100);
const verifyMsg = posted.filter(p => p && p.type === "verifyIdle" && p.rootId === "root-d").pop();
assert(!!verifyMsg, "Case E: verifyIdle sent to host");
api.handleSessionTreeStatus({ rootId: "root-d", lsAvailable: true, rootRunState: "RUN_STATE_IDLE", activeChildCount: 1, activeChildIds: ["sub-99"], verifySeq: verifyMsg.verifySeq });
assert(api.state.sessions.get("root-d").phase === "waiting_bg", "Case E: LS active child prevented done");
assert(chimeCalls === 0, "Case E: no chime when LS reports active child");
// Two consecutive idle polls resolve waiting_bg -> pending_done -> verifyIdle -> done
api.handleSessionTreeStatus({ rootId: "root-d", lsAvailable: true, rootRunState: "RUN_STATE_IDLE", activeChildCount: 0, activeChildIds: [] });
api.handleSessionTreeStatus({ rootId: "root-d", lsAvailable: true, rootRunState: "RUN_STATE_IDLE", activeChildCount: 0, activeChildIds: [] });
assert(api.state.sessions.get("root-d").phase === "pending_done", "Case E: enters pending_done after 2 idle polls");
advance(2100);
const verifyMsg2 = posted.filter(p => p && p.type === "verifyIdle" && p.rootId === "root-d").pop();
api.handleSessionTreeStatus({ rootId: "root-d", lsAvailable: true, rootRunState: "RUN_STATE_IDLE", activeChildCount: 0, activeChildIds: [], verifySeq: verifyMsg2.verifySeq });
assert(api.state.sessions.get("root-d").phase === "done", "Case E: commits done when LS confirms all idle");
assert(chimeCalls > 0, "Case E: chimes once done is confirmed");

// Case F: USER_CANCELED exits waiting_bg cleanly without chime
const prevChimes = chimeCalls;
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root-a", terminationReason: "USER_CANCELED", fullyIdle: false });
assert(api.state.sessions.get("root-a").phase === "idle", "Case F: USER_CANCELED clears waiting_bg to idle");
assert(chimeCalls === prevChimes, "Case F: USER_CANCELED does not chime");

Date.now = realDateNow;
console.log("ALL_UI_TESTS_PASSED");
"@
  [System.IO.File]::WriteAllText($tmpJsTest, $jsCode, (New-Object System.Text.UTF8Encoding($false)))
  try {
    $nodeOut = & $nodeExe $tmpJsTest 2>&1
    Assert-True "UI state machine (fullyIdle, subagents, reparenting, debounce, verifyIdle, cancel)" ($LASTEXITCODE -eq 0 -and ($nodeOut -join "`n") -match "ALL_UI_TESTS_PASSED") "output: $($nodeOut -join '; ')"
  } finally {
    Remove-Item $tmpJsTest -Force -ErrorAction SilentlyContinue
  }
} else {
  Write-Host "  [SKIP] node.exe not found; skipping UI state-machine test." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "[Peri Tests] Passed: $passed, Failed: $failed" -ForegroundColor $(if ($failed -eq 0) { "Green" } else { "Red" })
if ($failed -gt 0) { exit 1 }
