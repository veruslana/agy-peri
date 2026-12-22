#!/usr/bin/env sh
# One-command installer on a remote SSH Linux server to forward Antigravity hooks to local Windows Peri.
# Usage: sh install-remote.sh [host-tag] [port]
set -eu

HOST_TAG="${1:-$(hostname -s 2>/dev/null || hostname)}"
PORT="${2:-47891}"
PLUGIN_DIR="${HOME}/.gemini/config/plugins/agy-peri-remote"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

mkdir -p "$PLUGIN_DIR/scripts"
cp "$SCRIPT_DIR/peri-remote-hook.sh" "$PLUGIN_DIR/scripts/peri-remote-hook.sh"
chmod +x "$PLUGIN_DIR/scripts/peri-remote-hook.sh"

cat > "$PLUGIN_DIR/config.env" <<EOF
PERI_HOST_TAG="${HOST_TAG}"
PERI_PORT="${PORT}"
PERI_ENDPOINT="http://127.0.0.1:${PORT}/event"
EOF

cat > "$PLUGIN_DIR/plugin.json" <<EOF
{
  "name": "agy-peri-remote",
  "displayName": "Peri Remote Forwarder",
  "version": "0.1.2",
  "description": "Forwards Antigravity hook telemetry from remote host (${HOST_TAG}) to your local Peri desktop overlay over SSH RemoteForward."
}
EOF

cat > "$PLUGIN_DIR/hooks.json" <<EOF
{
  "agy-peri-remote-telemetry": {
    "SessionStart": [
      { "type": "command", "command": "scripts/peri-remote-hook.sh", "timeout": 3 }
    ],
    "PreInvocation": [
      { "type": "command", "command": "scripts/peri-remote-hook.sh", "timeout": 3 }
    ],
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          { "type": "command", "command": "scripts/peri-remote-hook.sh", "timeout": 3 }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "*",
        "hooks": [
          { "type": "command", "command": "scripts/peri-remote-hook.sh", "timeout": 3 }
        ]
      }
    ],
    "Stop": [
      { "type": "command", "command": "scripts/peri-remote-hook.sh", "timeout": 3 }
    ]
  }
}
EOF

echo "[Peri Remote] Installed to $PLUGIN_DIR (host tag: $HOST_TAG, port: $PORT)"

if command -v curl >/dev/null 2>&1 && curl -sSf -m 1 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
  echo "[Peri Remote] Connected to local Peri via SSH RemoteForward (127.0.0.1:${PORT}). Ready!"
else
  echo "[Peri Remote] Local Peri bridge not reachable on 127.0.0.1:${PORT} yet."
  echo "[Peri Remote] Add this to your local ~/.ssh/config under Host ${HOST_TAG} and reconnect SSH:"
  echo "  RemoteForward ${PORT} 127.0.0.1:${PORT}"
fi
