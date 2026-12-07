#!/bin/zsh
# Builds a universal (Apple Silicon + Intel) Mavka.app and packages it
# as build/Mavka-<version>.dmg with a drag-to-Applications layout.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
OUT=build/dmg
APP="$OUT/Mavka.app"
DMG="build/Mavka-$VERSION.dmg"

rm -rf "$OUT" "$DMG"
mkdir -p "$APP/Contents/MacOS"

for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 \
    -target "$ARCH-apple-macos15.0" \
    Sources/main.swift \
    -o "$OUT/Mavka-$ARCH"
done
lipo -create "$OUT/Mavka-arm64" "$OUT/Mavka-x86_64" \
  -output "$APP/Contents/MacOS/Mavka"
rm "$OUT"/Mavka-arm64 "$OUT"/Mavka-x86_64

cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier local.mavka "$APP"

ln -s /Applications "$OUT/Applications"
hdiutil create -volname "Mavka $VERSION" -srcfolder "$OUT" \
  -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$OUT"

echo "Created: $DMG"

# Copy it to the download site: the .dmg, and a .zip of it (pages hosted in Claude can only offer a .zip).
mkdir -p website/download
rm -f website/download/Mavka-*(N)
cp "$DMG" "website/download/Mavka-$VERSION.dmg"
(cd build && zip -q -X "../website/download/Mavka-$VERSION.zip" "Mavka-$VERSION.dmg")
cp "website/download/Mavka-$VERSION.zip" website/download/Mavka-latest.zip
cp "$DMG" website/download/Mavka-latest.dmg
echo "Updated: website/download/"
