#!/usr/bin/env bash
# Build Peri for macOS (bin/agy-peri & bin/agy-peri-hook) using Apple's built-in Swift compiler.
# Zero external dependencies required (no Node.js, Rust, Python, or Electron needed).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$ROOT/bin"
mkdir -p "$BIN_DIR"

# Prefer full Xcode toolchain when installed (avoids mismatched CommandLineTools SDK on newer macOS)
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

SWIFTC="$(xcrun --find swiftc 2>/dev/null || command -v swiftc || true)"
if [ -z "$SWIFTC" ]; then
  echo "[Peri] Error: swiftc not found. Please install Xcode or Xcode Command Line Tools (xcode-select --install)." >&2
  exit 1
fi

SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
SDK_ARGS=()
if [ -n "$SDK_PATH" ]; then
  SDK_ARGS=(-sdk "$SDK_PATH")
fi

# Optional universal build: pass --universal to build arm64 + x86_64 fat binaries
UNIVERSAL=0
for arg in "$@"; do
  if [ "$arg" = "--universal" ]; then
    UNIVERSAL=1
  fi
done

# Stop running Peri instance if rebuilding in-place
pkill -x "agy-peri" 2>/dev/null || true
sleep 0.15

SHARED_SRC="$ROOT/src/macos/shared/PeriConstants.swift"
HOOK_SRC="$ROOT/src/macos/hook/HookBridge.swift"
HOST_SRCS=(
  "$SHARED_SRC"
  "$ROOT/src/macos/host/PeriModels.swift"
  "$ROOT/src/macos/host/PeriSchemeHandler.swift"
  "$ROOT/src/macos/host/PeriIpcServers.swift"
  "$ROOT/src/macos/host/ConversationServiceClient.swift"
  "$ROOT/src/macos/host/AgyWindowMonitor.swift"
  "$ROOT/src/macos/host/PeriOverlayController.swift"
  "$ROOT/src/macos/host/main.swift"
)

compile_target() {
  local out_path="$1"
  local arch="$2"
  shift 2
  local extra_flags=()
  if [ -n "$arch" ]; then
    extra_flags+=(-target "${arch}-apple-macos13.0")
  fi
  "$SWIFTC" -O -swift-version 5 ${SDK_ARGS[@]+"${SDK_ARGS[@]}"} ${extra_flags[@]+"${extra_flags[@]}"} "$@" -o "$out_path"
}

echo "[Peri] Using Swift compiler: $SWIFTC"

if [ "$UNIVERSAL" = "1" ]; then
  echo "[Peri] Compiling universal (arm64 + x86_64) bin/agy-peri-hook..."
  compile_target "$BIN_DIR/agy-peri-hook.arm64" "arm64" "$SHARED_SRC" "$HOOK_SRC"
  compile_target "$BIN_DIR/agy-peri-hook.x86_64" "x86_64" "$SHARED_SRC" "$HOOK_SRC"
  lipo -create -output "$BIN_DIR/agy-peri-hook" "$BIN_DIR/agy-peri-hook.arm64" "$BIN_DIR/agy-peri-hook.x86_64"
  rm -f "$BIN_DIR/agy-peri-hook.arm64" "$BIN_DIR/agy-peri-hook.x86_64"

  echo "[Peri] Compiling universal (arm64 + x86_64) bin/agy-peri..."
  compile_target "$BIN_DIR/agy-peri.arm64" "arm64" "${HOST_SRCS[@]}" -framework AppKit -framework WebKit -framework CoreGraphics -framework ApplicationServices
  compile_target "$BIN_DIR/agy-peri.x86_64" "x86_64" "${HOST_SRCS[@]}" -framework AppKit -framework WebKit -framework CoreGraphics -framework ApplicationServices
  lipo -create -output "$BIN_DIR/agy-peri" "$BIN_DIR/agy-peri.arm64" "$BIN_DIR/agy-peri.x86_64"
  rm -f "$BIN_DIR/agy-peri.arm64" "$BIN_DIR/agy-peri.x86_64"
else
  echo "[Peri] Compiling bin/agy-peri-hook..."
  compile_target "$BIN_DIR/agy-peri-hook" "" "$SHARED_SRC" "$HOOK_SRC"

  echo "[Peri] Compiling bin/agy-peri..."
  compile_target "$BIN_DIR/agy-peri" "" "${HOST_SRCS[@]}" -framework AppKit -framework WebKit -framework CoreGraphics -framework ApplicationServices
fi

chmod +x "$BIN_DIR/agy-peri-hook" "$BIN_DIR/agy-peri"

# Ad-hoc sign binaries so macOS runs them smoothly without code-signature warnings
if command -v codesign >/dev/null 2>&1; then
  codesign --force --sign - "$BIN_DIR/agy-peri-hook" >/dev/null 2>&1 || true
  codesign --force --sign - "$BIN_DIR/agy-peri" >/dev/null 2>&1 || true
fi

echo "[Peri] macOS build complete!"
ls -lh "$BIN_DIR/agy-peri-hook" "$BIN_DIR/agy-peri"
