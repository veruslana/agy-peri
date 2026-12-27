#!/usr/bin/env sh
# Forward Antigravity hook events from a remote SSH Linux server to local Peri over SSH RemoteForward.
# Requires in local ~/.ssh/config:
#   Host my-server
#     RemoteForward 47891 127.0.0.1:47891

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/../config.env" ]; then
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/../config.env"
fi

PERI_HOST_TAG="${PERI_HOST_TAG:-$(hostname -s 2>/dev/null || hostname)}"
PERI_PORT="${PERI_PORT:-47891}"
PERI_ENDPOINT="${PERI_ENDPOINT:-http://127.0.0.1:${PERI_PORT}/event}"

DRY_RUN=0
for arg in "$@"; do
  if [ "$arg" = "--dry-run" ]; then
    DRY_RUN=1
  fi
done

PAYLOAD="$(cat)"
EVENT_NAME=""
FORWARD=""

PY_BIN=""
if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then
  PY_BIN="python3"
elif command -v python >/dev/null 2>&1 && python -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then
  PY_BIN="python"
fi

if [ -n "$PY_BIN" ]; then
  PY_SCRIPT='
import json, os, re, sys, time, urllib.request

raw = sys.stdin.buffer.read().decode("utf-8", errors="replace")
host = os.environ.get("PERI_HOST_TAG", "remote").strip() or "remote"

RX_SUBAGENT_ID = re.compile(r"\\?\"conversationId\\?\"\s*:\s*\\?\"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\\?\"")
RX_SENDER_UUID = re.compile(r"sender=([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?![/\w-])")
RX_BG_START = re.compile(r"Tool is running as a background task with task id:\s*([A-Za-z0-9_./-]+)")
RX_BG_DONE = re.compile(r"Task id \\?\"([^\"\\]+)\\?\" (?:finished|was canceled|was cancelled|exited|failed)|Task \\?\"([^\"\\]+)\\?\" (?:cancelled|canceled|killed)|sender=([0-9a-fA-F-]{36}/task-[0-9]+)")

ASYNC_TOOLS = {
    "invoke_subagent", "run_command", "run_workflow",
    "swarm", "schedule", "manage_subagents", "manage_task"
}

def clean_single(text, max_len):
    if not text:
        return ""
    s = re.sub(r"\s+", " ", str(text)).strip()
    if len(s) > max_len:
        s = s[: max_len - 1].rstrip() + "\u2026"
    return s

def clean_md(text, max_len):
    if not text:
        return ""
    s = re.sub(r"```[\s\S]*?```", " ", str(text))
    s = re.sub(r"\[([^\]]+)\]\([^\)]+\)", r"\1", s)
    s = re.sub(r"[#>*`~_]+", " ", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(s) > max_len:
        s = s[: max_len - 1].rstrip() + "\u2026"
    return s

def inspect_transcript(tpath, ev, extract_async):
    try:
        if not tpath or not os.path.isfile(tpath):
            return
        size = os.path.getsize(tpath)
        max_bytes = 256 * 1024 if extract_async else 48 * 1024
        to_read = min(size, max_bytes)
        if to_read <= 0:
            return
        with open(tpath, "rb") as f:
            f.seek(size - to_read)
            tail = f.read(to_read).decode("utf-8", errors="ignore")
        lines = [ln.strip() for ln in tail.splitlines() if ln.strip()]

        for line in reversed(lines):
            if not (line.startswith("{") and line.endswith("}")):
                continue
            if "\"USER_INPUT\"" in line:
                break
            if "\"PLANNER_RESPONSE\"" not in line:
                continue
            try:
                obj = json.loads(line)
                content = obj.get("content")
                if content:
                    cleaned = clean_md(content, 115)
                    if len(cleaned) >= 4:
                        ev["responsePreview"] = cleaned
                        break
            except Exception:
                pass

        if not extract_async:
            return

        spawned = []
        spawned_set = set()
        completed = set()
        running_bg = set()
        prev_daemon = False

        for line in lines:
            if not (line.startswith("{") and line.endswith("}")):
                continue
            if "All your subagents and background tasks have been stopped due to server restart" in line:
                spawned.clear()
                spawned_set.clear()
                completed.clear()
                running_bg.clear()
                prev_daemon = False
                continue
            if "\"PLANNER_RESPONSE\"" in line:
                prev_daemon = ("IsDaemon" in line and "true" in line.lower())
                continue
            if "Created the following subagent:" in line:
                for m in RX_SUBAGENT_ID.finditer(line):
                    cid = m.group(1)
                    if cid not in spawned_set:
                        spawned_set.add(cid)
                        spawned.append(cid)
                    completed.discard(cid)
            if "Tool is running as a background task with task id:" in line and not prev_daemon:
                m = RX_BG_START.search(line)
                if m:
                    tid = m.group(1).rstrip("\\\",.;")
                    if tid:
                        running_bg.add(tid)
            if "\"SYSTEM_MESSAGE\"" in line or "cancelled" in line.lower() or "canceled" in line.lower() or "killed" in line.lower():
                for sm in RX_SENDER_UUID.finditer(line):
                    cid = sm.group(1)
                    if cid in spawned_set:
                        completed.add(cid)
                for tm in RX_BG_DONE.finditer(line):
                    tid = tm.group(1) or tm.group(2) or tm.group(3) or ""
                    if tid:
                        running_bg.discard(tid)

        if spawned:
            ev["spawnedChildren"] = spawned
        if completed:
            ev["completedChildren"] = sorted(completed)
        ev["activeBgTaskCount"] = len(running_bg)
    except Exception:
        pass

def query_remote_ls_meta(cid, ev):
    addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    tok = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    if not addr or not tok or not cid:
        return
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        req = urllib.request.Request(
            f"http://{addr}/product.v1.ConversationService/GetConversation",
            data=json.dumps({"conversationId": cid}).encode("utf-8"),
            headers={
                "Content-Type": "application/json",
                "Connect-Protocol-Version": "1",
                "x-antigravity-csrf-token": tok,
            },
            method="POST",
        )
        with opener.open(req, timeout=0.18) as resp:
            data = json.loads(resp.read().decode("utf-8", errors="ignore"))
        meta = data.get("metadata") if isinstance(data, dict) else None
        if isinstance(meta, dict):
            if meta.get("parentConversationId"):
                ev["parentConversationId"] = str(meta["parentConversationId"])
            if meta.get("rootConversationId"):
                ev["rootConversationId"] = str(meta["rootConversationId"])
        ann = data.get("annotations") if isinstance(data, dict) else None
        if isinstance(ann, dict) and ann.get("title"):
            ev["conversationTitle"] = clean_single(ann["title"], 90)
    except Exception:
        pass

try:
    src = json.loads(raw) if raw.strip() else {}
    if not isinstance(src, dict):
        src = {}
except Exception:
    src = {}

event_name = str(src.get("hookEventName") or "")
ev = {
    "ts": int(time.time() * 1000),
    "host": host,
    "hookEventName": event_name or "Unknown",
}

for k in ("conversationId", "modelName", "invocationNum", "stepIdx", "terminationReason", "fullyIdle", "continuationActive", "error", "cwd"):
    if k in src and src[k] is not None:
        ev[k] = src[k]

if src.get("lastUserInput"):
    ev["lastUserInput"] = clean_single(src["lastUserInput"], 120)

tc = src.get("toolCall")
if isinstance(tc, dict):
    tname = str(tc.get("name") or "")
    ev["toolName"] = tname
    args = tc.get("args") if isinstance(tc.get("args"), dict) else {}
    detail = ""
    for k in ("focus", "toolSummary", "Path", "CommandLine", "query", "Description", "Role", "Action"):
        v = args.get(k)
        if v is not None:
            val = clean_single(v, 68)
            if not val:
                continue
            if k == "Path":
                val = os.path.basename(val.replace("\\", "/")) or val
            detail = val
            break
    ev["toolDetail"] = detail

    if tname == "update_focus" and args.get("focus"):
        ev["focusText"] = clean_single(args["focus"], 90)
    elif tname == "update_steps" and isinstance(args.get("steps"), list):
        total = 0
        done = 0
        current = ""
        for item in args["steps"]:
            if not isinstance(item, dict):
                continue
            total += 1
            st = str(item.get("status") or "")
            title = str(item.get("title") or "")
            if st in ("done", "skipped"):
                done += 1
            elif st == "in_progress" and not current:
                current = clean_single(title, 64)
        if total > 0:
            ev["stepsTotal"] = total
            ev["stepsDone"] = done
            if current:
                ev["currentStep"] = current

if event_name in ("Stop", "PreInvocation", "PostToolUse") and src.get("transcriptPath"):
    need_async = event_name in ("Stop", "PreInvocation") or (event_name == "PostToolUse" and ev.get("toolName") in ASYNC_TOOLS)
    inspect_transcript(str(src["transcriptPath"]), ev, need_async)

if event_name in ("SessionStart", "PreInvocation", "Stop") and ev.get("conversationId"):
    query_remote_ls_meta(str(ev["conversationId"]), ev)

out = event_name + "\n" + json.dumps(ev, ensure_ascii=False, separators=(",", ":")) + "\n"
sys.stdout.buffer.write(out.encode("utf-8"))
sys.stdout.buffer.flush()
'
  PY_OUT="$(printf '%s' "$PAYLOAD" | PYTHONUTF8=1 PYTHONIOENCODING=utf-8 PERI_HOST_TAG="$PERI_HOST_TAG" "$PY_BIN" -c "$PY_SCRIPT" 2>/dev/null)"
  if [ -n "$PY_OUT" ]; then
    EVENT_NAME="$(printf '%s\n' "$PY_OUT" | sed -n '1p' | tr -d '\r')"
    FORWARD="$(printf '%s\n' "$PY_OUT" | sed -n '2p' | tr -d '\r')"
  fi
fi

# Fallback when python3 is unavailable: inject "host" into raw JSON safely
if [ -z "$FORWARD" ]; then
  SAFE_HOST="$(printf '%s' "$PERI_HOST_TAG" | tr -d '\r\n"' )"
  if printf '%s' "$PAYLOAD" | grep -q '^{'; then
    FORWARD="{\"host\":\"${SAFE_HOST}\",${PAYLOAD#\{}"
  else
    FORWARD="{\"host\":\"${SAFE_HOST}\"}"
  fi
  case "$PAYLOAD" in
    *'"hookEventName":"Stop"'*|*'"hookEventName": "Stop"'*)
      EVENT_NAME="Stop"
      ;;
    *'"hookEventName":"PreToolUse"'*|*'"hookEventName": "PreToolUse"'*)
      EVENT_NAME="PreToolUse"
      ;;
  esac
fi

if [ "$DRY_RUN" = "1" ]; then
  printf '%s' "$FORWARD" >&2
else
  # Disable Expect: 100-continue and use short timeout so Antigravity is never delayed
  curl -sS -m 0.5 -X POST "$PERI_ENDPOINT" \
    -H "Content-Type: application/json" \
    -H "Expect:" \
    --data-binary "$FORWARD" >/dev/null 2>&1 || true
fi

# Emit strictly valid protojson hook response
case "$EVENT_NAME" in
  Stop)
    printf '{"decision":"stop"}'
    ;;
  PreToolUse)
    printf '{"decision":"allow"}'
    ;;
  *)
    printf '{}'
    ;;
esac
