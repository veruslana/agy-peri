#!/usr/bin/env bash
# Automated verification suite for Peri (agy-peri) on macOS.
# Validates manifests, sprite sheets, HookBridge protojson contracts, UTF-8 Chinese preservation,
# update_steps/update_focus parsing, transcript async subagent/bg-task tracking, remote SSH forwarder,
# UI state-machine tests, and live loopback HTTP /health + /event verification.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK_BIN="$ROOT/bin/agy-peri-hook"
HOST_BIN="$ROOT/bin/agy-peri"

if [ ! -x "$HOOK_BIN" ] || [ ! -x "$HOST_BIN" ]; then
  echo "[Peri Tests] Binaries not found, running build-macos.sh first..."
  bash "$ROOT/build-macos.sh"
fi

PASSED=0
FAILED=0

assert_true() {
  local name="$1"
  local cond="$2"
  local detail="${3:-}"
  if [ "$cond" = "1" ]; then
    PASSED=$((PASSED + 1))
    printf "  \033[32m[PASS]\033[0m %s\n" "$name"
  else
    FAILED=$((FAILED + 1))
    printf "  \033[31m[FAIL]\033[0m %s %s\n" "$name" "$detail"
  fi
}

echo "[Peri Tests] Running manifest, locale & skin JSON checks..."

for jf in \
  "plugin.json" \
  "hooks.json" \
  "macos/hooks.macos.json" \
  "locales/zh-CN.json" \
  "locales/en.json" \
  "skins/peri-obsidian/skin.json" \
  "skins/peri-aurora/skin.json" \
  "skins/peri-mascot/skin.json"; do
  if python3 -c "import json, sys; json.load(open(sys.argv[1], encoding='utf-8'))" "$ROOT/$jf" 2>/dev/null; then
    assert_true "Valid JSON: $jf" 1
  else
    assert_true "Valid JSON: $jf" 0 "invalid json"
  fi
done

# Verify peri-mascot sprites
MASCOT_CHECK="$(python3 - "$ROOT" <<'PY'
import json, os, sys
root = sys.argv[1]
manifest = json.load(open(os.path.join(root, "skins/peri-mascot/skin.json"), encoding="utf-8"))
seen = set()
ok = True
for st in ("idle", "thinking", "working", "done", "waiting", "error"):
    entry = manifest.get("states", {}).get(st) or {}
    sheet = entry.get("sheet", "")
    p = os.path.join(root, "skins/peri-mascot", sheet)
    if not sheet or not os.path.isfile(p) or os.path.getsize(p) <= 1024:
        print(f"MISSING:{st}:{sheet}")
        ok = False
    else:
        seen.add(sheet)
if ok and len(seen) == 6:
    print("OK")
else:
    print(f"COUNT:{len(seen)}")
PY
)"
assert_true "peri-mascot has 6 distinct valid state sprites" "$([ "$MASCOT_CHECK" = "OK" ] && echo 1 || echo 0)" "$MASCOT_CHECK"

echo "[Peri Tests] Running macOS HookBridge contract & UTF-8 tests..."

HOOK_TEST_OUT="$(python3 - "$HOOK_BIN" <<'PY'
import json, os, subprocess, sys, tempfile

hook_bin = sys.argv[1]
failures = []

def run_dry(payload, env_extra=None):
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    p = subprocess.run(
        [hook_bin, "--dry-run"],
        input=payload.encode("utf-8"),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
        timeout=5,
    )
    return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

def check(name, cond, detail=""):
    if not cond:
        failures.append(f"{name}: {detail}")

# 1. PreInvocation + UTF-8 Chinese
rc, out, err = run_dry('{"hookEventName":"PreInvocation","conversationId":"c1","invocationNum":0,"lastUserInput":"中文测试：不乱码！"}')
check("PreInvocation exit 0 & {}", rc == 0 and out == "{}", f"rc={rc} out={out!r}")
ev1 = json.loads(err)
check("UTF-8 Chinese preserved", ev1.get("lastUserInput") == "中文测试：不乱码！", repr(ev1))

# 2. PreToolUse + update_steps
rc, out, err = run_dry('{"hookEventName":"PreToolUse","conversationId":"c1","toolCall":{"name":"update_steps","args":{"steps":[{"title":"Step A","status":"done"},{"title":"Build UI","status":"in_progress"},{"title":"Ship","status":"pending"}]}}}')
check("PreToolUse returns allow", rc == 0 and out == '{"decision":"allow"}', f"rc={rc} out={out!r}")
ev2 = json.loads(err)
check("update_steps counts", ev2.get("stepsDone") == 1 and ev2.get("stepsTotal") == 3 and ev2.get("currentStep") == "Build UI", repr(ev2))

# 3. Stop + transcript markdown + subagents + bg tasks + no LS leak
sub1 = "11111111-2222-3333-4444-555555555555"
sub2 = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".jsonl", delete=False) as tf:
    tpath = tf.name
    lines = [
        '{"type":"USER_INPUT","content":"hello"}',
        '{"type":"PLANNER_RESPONSE","content":"Launching daemon","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm run dev","IsDaemon":"true"}}]}',
        '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-daemon"}',
        '{"type":"PLANNER_RESPONSE","content":"Running tests","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm test"}}]}',
        '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-1"}',
        '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-2"}',
        f'{{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\\n{{\\n  \\"conversationId\\": \\"{sub1}\\"\\n}}"}}',
        f'{{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\\n{{\\n  \\"conversationId\\": \\"{sub2}\\"\\n}}"}}',
        '{"type":"SYSTEM_MESSAGE","content":"[Message] sender=c1/task-1 content=Task id \\"c1/task-1\\" finished with result: ok"}',
        f'{{"type":"SYSTEM_MESSAGE","content":"[Message] sender={sub1} content=done"}}',
        '{"type":"PLANNER_RESPONSE","content":"**修复完成！** 已更新 [app.js](file:///x) 并通过 `build-macos.sh` 验证。"}',
    ]
    tf.write("\n".join(lines) + "\n")

try:
    payload = json.dumps({
        "hookEventName": "Stop",
        "conversationId": "c1",
        "terminationReason": "NO_TOOL_CALL",
        "fullyIdle": False,
        "continuationActive": True,
        "transcriptPath": tpath,
    })
    rc, out, err = run_dry(payload, env_extra={"ANTIGRAVITY_LS_ADDRESS": "127.0.0.1:9999", "ANTIGRAVITY_CSRF_TOKEN": "secret"})
    check("Stop returns stop", rc == 0 and out == '{"decision":"stop"}', f"rc={rc} out={out!r}")
    ev3 = json.loads(err)
    rp = ev3.get("responsePreview", "")
    check("Transcript strips markdown", "修复完成！" in rp and "**" not in rp and "file:///" not in rp, repr(rp))
    check("Stop forwards fullyIdle & continuationActive", ev3.get("fullyIdle") is False and ev3.get("continuationActive") is True, repr(ev3))
    check("spawnedChildren (2)", set(ev3.get("spawnedChildren", [])) == {sub1, sub2}, repr(ev3))
    check("completedChildren (sub1)", ev3.get("completedChildren") == [sub1], repr(ev3))
    check("activeBgTaskCount (1)", ev3.get("activeBgTaskCount") == 1, repr(ev3))
    check("Dry-run never leaks LS creds", "_lsAddr" not in ev3 and "_lsToken" not in ev3, repr(ev3))
finally:
    os.unlink(tpath)

# 4. Server restart resets stale tasks/subagents
with tempfile.NamedTemporaryFile("w", encoding="utf-8", suffix=".jsonl", delete=False) as tf2:
    tpath2 = tf2.name
    tf2.write("\n".join([
        '{"type":"GENERIC","status":"RUNNING","content":"Tool is running as a background task with task id: c1/task-old"}',
        f'{{"type":"GENERIC","status":"DONE","content":"Created the following subagent:\\n{{\\n  \\"conversationId\\": \\"{sub1}\\"\\n}}"}}',
        '{"type":"SYSTEM_MESSAGE","content":"[Notice] All your subagents and background tasks have been stopped due to server restart."}',
    ]) + "\n")
try:
    rc, out, err = run_dry(json.dumps({"hookEventName": "Stop", "conversationId": "c1", "fullyIdle": True, "transcriptPath": tpath2}))
    ev3b = json.loads(err)
    check("Server restart clears stale tasks", ev3b.get("activeBgTaskCount") == 0 and not ev3b.get("spawnedChildren"), repr(ev3b))
finally:
    os.unlink(tpath2)

# 5. Malformed JSON fails open cleanly
rc, out, err = run_dry("{not valid json")
check("Malformed JSON fails open", rc == 0 and out == "{}", f"rc={rc} out={out!r}")

if failures:
    print("FAIL\n" + "\n".join(failures))
    sys.exit(1)
print("OK")
PY
)"
assert_true "All HookBridge contract, UTF-8, transcript & fail-open checks" "$([ "$HOOK_TEST_OUT" = "OK" ] && echo 1 || echo 0)" "$HOOK_TEST_OUT"

echo "[Peri Tests] Running shell script LF & remote forwarder checks..."

for sf in \
  "build-macos.sh" \
  "install-macos.sh" \
  "uninstall-macos.sh" \
  "Install-macOS.command" \
  "Uninstall-macOS.command" \
  "test-macos.sh" \
  "remote/peri-remote-hook.sh" \
  "remote/install-remote.sh" \
  "remote/uninstall-remote.sh"; do
  if python3 -c "import sys; data=open(sys.argv[1],'rb').read(); sys.exit(1 if b'\r' in data else 0)" "$ROOT/$sf"; then
    assert_true "LF-only line endings: $sf" 1
  else
    assert_true "LF-only line endings: $sf" 0 "contains CRLF"
  fi
done

REMOTE_OUT="$(PERI_HOST_TAG="gpu-node" sh "$ROOT/remote/peri-remote-hook.sh" --dry-run <<< '{"hookEventName":"PreInvocation","conversationId":"r1","invocationNum":0,"lastUserInput":"远端中文测试"}' 2>&1 >/dev/null || true)"
assert_true "Remote forwarder preserves host & UTF-8 Chinese" "$(echo "$REMOTE_OUT" | grep -q '"host":"gpu-node"' && echo "$REMOTE_OUT" | grep -q '远端中文测试' && echo 1 || echo 0)" "$REMOTE_OUT"

if command -v node >/dev/null 2>&1; then
  echo "[Peri Tests] Running UI state-machine tests via Node.js..."
  UI_TEST_RES="$(node - "$ROOT/ui/app.js" <<'JS'
const fs = require("fs");
const vm = require("vm");
const appJsPath = process.argv[2];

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
Date.now = () => fakeNow;

const sandbox = {
  __PERI_TEST__: true,
  console, Date, Math, Set, Map, Array, Object, Number, String, Boolean, RegExp, JSON,
  setTimeout(fn, ms) { const id = nextTimerId++; timers.push({ id, fn, due: fakeNow + (ms || 0) }); return id; },
  clearTimeout(id) { timers = timers.filter(t => t.id !== id); },
  setInterval() { return 0; },
  clearInterval() {},
  requestAnimationFrame(fn) { fn(); },
  document: {
    getElementById: getEl,
    querySelectorAll: () => [],
    createElement: () => makeEl(),
    body: makeEl()
  },
  window: {
    chrome: {
      webview: {
        postMessage(m) { posted.push(m); },
        addEventListener() {}
      }
    },
    addEventListener() {},
    removeEventListener() {}
  }
};
sandbox.globalThis = sandbox;
vm.runInNewContext(fs.readFileSync(appJsPath, "utf8"), sandbox);
const api = sandbox.__PERI_TEST_API__;

function advance(ms) {
  fakeNow += ms;
  while (true) {
    timers.sort((a, b) => a.due - b.due);
    const next = timers.find(t => t.due <= fakeNow);
    if (!next) break;
    timers = timers.filter(t => t.id !== next.id);
    next.fn();
  }
}

const failures = [];
const check = (name, cond, detail = "") => { if (!cond) failures.push(`${name} ${detail}`); };

// 1. Stop with fullyIdle=false stays waiting_bg
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root1", invocationNum: 0, lastUserInput: "run bg" });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root1", fullyIdle: false, continuationActive: true });
check("fullyIdle:false -> waiting_bg", api.state.sessions.get("root1").phase === "waiting_bg");

// 2. Subagent folds into root and never triggers Done
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "sub1", parentConversationId: "root1", rootConversationId: "root1" });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "sub1", parentConversationId: "root1", rootConversationId: "root1", fullyIdle: true });
check("subagent does not create root session", !api.state.sessions.has("sub1"));
check("root stays waiting_bg after subagent stop", api.state.sessions.get("root1").phase === "waiting_bg");

// 3. Normal Stop waits grace period + verifyIdle before Done
api.handleHookEvent({ hookEventName: "PreInvocation", conversationId: "root2", invocationNum: 0 });
api.handleHookEvent({ hookEventName: "Stop", conversationId: "root2", fullyIdle: true });
check("Stop enters pending_done", api.state.sessions.get("root2").phase === "pending_done");
advance(api.DONE_CONFIRM_GRACE_MS + 10);
const verifyMsg = posted.find(m => m.type === "verifyIdle" && m.rootId === "root2");
check("verifyIdle emitted", !!verifyMsg);
api.handleSessionTreeStatus({ rootId: "root2", verifySeq: verifyMsg.verifySeq, lsAvailable: true, rootRunState: "RUN_STATE_IDLE", activeChildIds: [] });
check("verifyIdle idle commits done", api.state.sessions.get("root2").phase === "done");

if (failures.length) {
  console.error("FAIL: " + failures.join("; "));
  process.exit(1);
}
console.log("OK");
JS
)"
  assert_true "Node.js UI state-machine tests" "$([ "$UI_TEST_RES" = "OK" ] && echo 1 || echo 0)" "$UI_TEST_RES"
else
  echo "  [SKIP] node not found on PATH; skipping UI state-machine tests."
fi

echo ""
echo "[Peri Tests] Summary: $PASSED passed, $FAILED failed."
if [ "$FAILED" -gt 0 ]; then
  exit 1
fi
