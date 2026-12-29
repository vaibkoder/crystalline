#!/bin/bash
# Builds build/Crystalline.app. Set SIGN_ID to a Developer ID to sign for distribution.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
swift build -c release --product Crystalline
swift build -c release --product crystalline-cli
BIN="$(swift build -c release --show-bin-path)"
APP="build/Crystalline.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Crystalline" "$APP/Contents/MacOS/Crystalline"
cp "$BIN/crystalline-cli" "$APP/Contents/MacOS/crystalline-cli"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
if [ ! -f build/Crystalline.icns ]; then
  swift scripts/make-icon.swift build/Crystalline.iconset
  iconutil -c icns build/Crystalline.iconset -o build/Crystalline.icns
fi
cp build/Crystalline.icns "$APP/Contents/Resources/Crystalline.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Crystalline</string>
  <key>CFBundleDisplayName</key><string>Crystalline</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID:-local.crystalline}</string>
  <key>CFBundleExecutable</key><string>Crystalline</string>
  <key>CFBundleIconFile</key><string>Crystalline</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License. Copyright © 2026 Crystalline contributors.</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Photo</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array>
      <string>public.camera-raw-image</string><string>public.heic</string><string>public.jpeg</string><string>public.tiff</string><string>public.png</string>
    </array>
  </dict></array>
</dict></plist>
PLIST
codesign --force --sign "${SIGN_ID:--}" ${SIGN_ID:+--options runtime --timestamp} "$APP/Contents/MacOS/crystalline-cli"
codesign --force --sign "${SIGN_ID:--}" ${SIGN_ID:+--options runtime --timestamp} "$APP"
echo "Built $APP"
