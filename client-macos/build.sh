#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVER_URL="${SERVER_URL:-http://127.0.0.1:8000/}"
INSTALL_DIR="${INSTALL_DIR:-/Applications/VaultClient.app}"

mkdir -p "$INSTALL_DIR/Contents/MacOS" "$INSTALL_DIR/Contents/Resources"

swiftc -O \
  -framework Cocoa \
  -framework WebKit \
  -framework UserNotifications \
  -framework ApplicationServices \
  -lsqlite3 \
  "$SCRIPT_DIR/main.swift" \
  "$SCRIPT_DIR/DailyChatCollector.swift" \
  -o "$INSTALL_DIR/Contents/MacOS/VaultClient"

cp "$SCRIPT_DIR/Info.plist" "$INSTALL_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :VaultServerURL $SERVER_URL" "$INSTALL_DIR/Contents/Info.plist"

ICON_SRC="$SCRIPT_DIR/../server/app/static/icons/icon-512.png"
if [ -f "$ICON_SRC" ] && command -v iconutil >/dev/null 2>&1; then
  ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET_DIR"
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null 2>&1
    dbl=$((sz * 2))
    if [ "$dbl" -le 512 ]; then
      sips -z "$dbl" "$dbl" "$ICON_SRC" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1
    fi
  done
  iconutil -c icns "$ICONSET_DIR" -o "$INSTALL_DIR/Contents/Resources/AppIcon.icns" 2>/dev/null || true
  rm -rf "$(dirname "$ICONSET_DIR")"
fi

codesign --force --deep --sign - "$INSTALL_DIR"
echo "Built and installed: $INSTALL_DIR (Server: $SERVER_URL)"
