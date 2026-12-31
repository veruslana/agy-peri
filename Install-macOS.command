#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
chmod +x ./install-macos.sh ./uninstall-macos.sh ./build-macos.sh 2>/dev/null || true
bash ./install-macos.sh --launch
echo ""
echo "[Peri] Done! Look for the Peri icon in your macOS menu bar."
echo "You can close this Terminal window now."
