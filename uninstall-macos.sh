#!/usr/bin/env bash
# Uninstall Peri (agy-peri) plugin from Antigravity on macOS.
set -euo pipefail

TARGET="$HOME/.gemini/config/plugins/agy-peri"
DATA_DIR="$HOME/Library/Application Support/AgyPeri"
PLIST="$HOME/Library/LaunchAgents/com.veruslana.agy-peri.plist"

PURGE_CONFIG=0
for arg in "$@"; do
  case "$arg" in
    --purge-config) PURGE_CONFIG=1 ;;
  esac
done

pkill -x "agy-peri" 2>/dev/null || true
sleep 0.2

if [ -f "$PLIST" ]; then
  rm -f "$PLIST"
  echo "[Peri] Removed LaunchAgent: $PLIST"
fi

if [ -d "$TARGET" ]; then
  rm -rf "$TARGET"
  echo "[Peri] Removed plugin directory: $TARGET"
else
  echo "[Peri] Plugin directory not found (already removed)."
fi

if [ "$PURGE_CONFIG" = "1" ] && [ -d "$DATA_DIR" ]; then
  rm -rf "$DATA_DIR"
  echo "[Peri] Purged config directory: $DATA_DIR"
fi

echo "[Peri] Uninstall complete."
