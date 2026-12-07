#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$SCRIPT_DIR/QwenSpark.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

APP_VERSION=""
if [[ -f "$REPO_ROOT/VERSION" ]]; then
  APP_VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/VERSION")"
fi
APP_VERSION="${APP_VERSION:-2.0.0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      APP_VERSION="${2:-}"
      APP_VERSION="${APP_VERSION#v}"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--version <X.Y.Z>]" >&2
      exit 2
      ;;
  esac
done

rm -rf "$APP_DIR" "$SCRIPT_DIR/LocalLLMToggle.app"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

swiftc -O -framework Cocoa \
  "$SCRIPT_DIR/QwenSpark.swift" \
  -o "$MACOS_DIR/QwenSpark"

if [[ -f "$REPO_ROOT/scripts/download_qwen4.sh" ]]; then
  cp "$REPO_ROOT/scripts/download_qwen4.sh" "$RESOURCES_DIR/download_qwen4.sh"
  chmod +x "$RESOURCES_DIR/download_qwen4.sh"
fi

if [[ -f "$SCRIPT_DIR/AppIcon.icns" ]]; then
  cp "$SCRIPT_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

cat <<EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>QwenSpark</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.riccardototi.qwenspark</string>
  <key>CFBundleName</key>
  <string>QwenSpark</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${APP_VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "Built: $APP_DIR (v${APP_VERSION})"
