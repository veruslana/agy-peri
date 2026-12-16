#!/usr/bin/env sh
# One-command installer on a remote SSH Linux server (e.g. `my-server`) to forward AGY hooks to your local Windows Peri overlay.
set -eu

HOST_TAG="${1:-$(hostname -s 2>/dev/null || hostname)}"
PLUGIN_DIR="${HOME}/.gemini/config/plugins/agy-peri-remote"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

mkdir -p "$PLUGIN_DIR/scripts"
cp "$SCRIPT_DIR/peri-remote-hook.sh" "$PLUGIN_DIR/scripts/peri-remote-hook.sh"
chmod +x "$PLUGIN_DIR/scripts/peri-remote-hook.sh"

cat > "$PLUGIN_DIR/plugin.json" <<EOF
{
  "name": "agy-peri-remote",
  "displayName": "Peri Remote Forwarder",
  "version": "0.1.0",
  "description": "Forwards Antigravity hook telemetry from remote host (${HOST_TAG}) to your local Peri desktop overlay over SSH RemoteForward."
}
EOF

cat > "$PLUGIN_DIR/hooks.json" <<EOF
{
  "agy-peri-remote-telemetry": {
    "SessionStart": [
      { "type": "command", "command": "PERI_HOST_TAG=${HOST_TAG} ./scripts/peri-remote-hook.sh", "timeout": 3 }
    ],
    "PreInvocation": [
      { "type": "command", "command": "PERI_HOST_TAG=${HOST_TAG} ./scripts/peri-remote-hook.sh", "timeout": 3 }
    ],
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          { "type": "command", "command": "PERI_HOST_TAG=${HOST_TAG} ./scripts/peri-remote-hook.sh", "timeout": 3 }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "*",
        "hooks": [
          { "type": "command", "command": "PERI_HOST_TAG=${HOST_TAG} ./scripts/peri-remote-hook.sh", "timeout": 3 }
        ]
      }
    ],
    "Stop": [
      { "type": "command", "command": "PERI_HOST_TAG=${HOST_TAG} ./scripts/peri-remote-hook.sh", "timeout": 3 }
    ]
  }
}
EOF

echo "[Peri Remote] Installed to $PLUGIN_DIR (host tag: $HOST_TAG)"
echo "[Peri Remote] Add this to your local ~/.ssh/config under Host $HOST_TAG:"
echo "  RemoteForward 47891 127.0.0.1:47891"
