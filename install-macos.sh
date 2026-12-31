#!/usr/bin/env bash
# Install or update Peri into ~/.gemini/config/plugins/agy-peri/ for Antigravity on macOS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$HOME/.gemini/config/plugins/agy-peri"

LAUNCH=0
REBUILD=0
for arg in "$@"; do
  case "$arg" in
    --launch|-l) LAUNCH=1 ;;
    --rebuild|-r) REBUILD=1 ;;
  esac
done

# Restore executable bits if extracted by an archive tool that dropped +x
if [ -f "$ROOT/bin/agy-peri" ] && [ -f "$ROOT/bin/agy-peri-hook" ]; then
  chmod +x "$ROOT/bin/agy-peri" "$ROOT/bin/agy-peri-hook" 2>/dev/null || true
fi

if [ "$REBUILD" = "1" ] || [ ! -x "$ROOT/bin/agy-peri" ] || [ ! -x "$ROOT/bin/agy-peri-hook" ]; then
  bash "$ROOT/build-macos.sh"
fi

# Stop any running instance before updating binaries
pkill -x "agy-peri" 2>/dev/null || true
sleep 0.2

mkdir -p "$TARGET"

cp -f "$ROOT/plugin.json" "$TARGET/plugin.json"
cp -f "$ROOT/macos/hooks.macos.json" "$TARGET/hooks.json"
if [ -f "$ROOT/README.md" ]; then
  cp -f "$ROOT/README.md" "$TARGET/README.md"
fi

for dir in assets ui skins locales; do
  if [ -d "$ROOT/$dir" ]; then
    rm -rf "$TARGET/$dir"
    cp -R "$ROOT/$dir" "$TARGET/$dir"
  fi
done

mkdir -p "$TARGET/bin"
cp -f "$ROOT/bin/agy-peri" "$TARGET/bin/agy-peri"
cp -f "$ROOT/bin/agy-peri-hook" "$TARGET/bin/agy-peri-hook"
chmod +x "$TARGET/bin/agy-peri" "$TARGET/bin/agy-peri-hook"

# Clear macOS Gatekeeper quarantine attribute on downloaded GitHub Release binaries
if command -v xattr >/dev/null 2>&1; then
  xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
fi

echo "[Peri] Installed Antigravity macOS plugin to: $TARGET"

if [ "$LAUNCH" = "1" ]; then
  nohup "$TARGET/bin/agy-peri" --show >/dev/null 2>&1 &
  disown || true
  echo "[Peri] Launched Peri floating overlay."
fi
