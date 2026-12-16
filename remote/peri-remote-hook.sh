#!/usr/bin/env sh
# Forward Antigravity hook events from a remote SSH Linux server to local Peri over SSH RemoteForward.
# Requires in local ~/.ssh/config:
#   Host my-server
#     RemoteForward 47891 127.0.0.1:47891

PERI_HOST_TAG="${PERI_HOST_TAG:-$(hostname -s 2>/dev/null || hostname)}"
PERI_ENDPOINT="${PERI_ENDPOINT:-http://127.0.0.1:47891/event}"

PAYLOAD="$(cat)"

# Inject "host":"<hostname>" into the JSON payload safely without jq/python dependency
if printf '%s' "$PAYLOAD" | grep -q '^{'; then
  FORWARD="{\"host\":\"${PERI_HOST_TAG}\",${PAYLOAD#\{}"
else
  FORWARD="{\"host\":\"${PERI_HOST_TAG}\"}"
fi

# Fire-and-forget with ultra-short timeout so Antigravity is never delayed
curl -sS -m 0.4 -X POST "$PERI_ENDPOINT" \
  -H "Content-Type: application/json" \
  --data-binary "$FORWARD" >/dev/null 2>&1 || true

# Emit strictly valid protojson hook response
case "$PAYLOAD" in
  *'"hookEventName":"Stop"'*|*'"hookEventName": "Stop"'*)
    printf '{"decision":"stop"}'
    ;;
  *'"hookEventName":"PreToolUse"'*|*'"hookEventName": "PreToolUse"'*)
    printf '{"decision":"allow"}'
    ;;
  *)
    printf '{}'
    ;;
esac
