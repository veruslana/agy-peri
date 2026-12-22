#!/usr/bin/env sh
# Uninstall Peri Remote Forwarder from a remote SSH Linux server.
set -eu

PLUGIN_DIR="${HOME}/.gemini/config/plugins/agy-peri-remote"

if [ -d "$PLUGIN_DIR" ]; then
  rm -rf "$PLUGIN_DIR"
  echo "[Peri Remote] Removed $PLUGIN_DIR"
else
  echo "[Peri Remote] Not installed at $PLUGIN_DIR"
fi
