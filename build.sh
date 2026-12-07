#!/bin/zsh
# Builds Mavka.app and installs it in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Mavka.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos15.0" \
  Sources/main.swift \
  -o "$APP/Contents/MacOS/Mavka"

cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier local.mavka "$APP"

DEST="$HOME/Applications/Mavka.app"
mkdir -p "$HOME/Applications"
pkill -x Mavka 2>/dev/null || true
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "Installed: $DEST"
echo "Launch with: open \"$DEST\""
