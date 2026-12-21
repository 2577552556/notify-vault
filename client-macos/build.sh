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
  -lsqlite3 \
  "$SCRIPT_DIR/main.swift" \
  -o "$INSTALL_DIR/Contents/MacOS/VaultClient"

cp "$SCRIPT_DIR/Info.plist" "$INSTALL_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :VaultServerURL $SERVER_URL" "$INSTALL_DIR/Contents/Info.plist"

codesign --force --deep --sign - "$INSTALL_DIR"
echo "Built and installed: $INSTALL_DIR (Server: $SERVER_URL)"
