#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
chmod +x ./uninstall-macos.sh 2>/dev/null || true
bash ./uninstall-macos.sh
echo ""
echo "You can close this Terminal window now."
