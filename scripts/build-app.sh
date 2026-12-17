#!/bin/bash
# Builds dist/Reef.app. Needs only Apple's Command Line Tools.
#   scripts/build-app.sh          release build
#   scripts/build-app.sh debug    debug build, with -render
#   scripts/build-app.sh package  release build for both chips, packed to share
set -euo pipefail
cd "$(dirname "$0")/.."
version=0.9.0
mode="${1:-release}"
config="$mode"
[ "$mode" = package ] && config=release
binary=$(mktemp -d)/Reef
if [ "$mode" = package ]; then
  for arch in arm64 x86_64; do
    swift build -c release --product Reef --triple "$arch-apple-macosx15.0" --scratch-path ".build/$arch"
    cp "$(swift build -c release --triple "$arch-apple-macosx15.0" --scratch-path ".build/$arch" --show-bin-path)/Reef" "$binary-$arch"
  done
  lipo -create "$binary-arm64" "$binary-x86_64" -output "$binary"
  # Debug symbols carry the builder's folder names.
  strip -S -x "$binary"
else
  swift build -c "$config" --product Reef
  cp "$(swift build -c "$config" --show-bin-path)/Reef" "$binary"
fi
app=dist/Reef.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Reef"
icons=$(mktemp -d)/AppIcon.iconset
mkdir -p "$icons"
swift scripts/icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Reef</string>
  <key>CFBundleIdentifier</key><string>local.reef.k86</string>
  <key>CFBundleName</key><string>Reef</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>Reef moves your keyboard's lights to the sound this Mac is playing. Nothing is recorded.</string>
</dict></plist>
P
sed -i '' "s/VERSION/$version/" "$app/Contents/Info.plist"
# A fixed identity keeps the Input Monitoring permission across rebuilds. With
# no such certificate this falls back to ad-hoc, and macOS asks every time.
identity=$(security find-identity -p codesigning | awk '/"Reef Local Signing"/ {print $2; exit}')
codesign --force --timestamp=none --sign "${identity:--}" "$app"
echo "Built $app"
if [ "$mode" = package ]; then
  codesign --verify --strict "$app"
  zip="dist/Reef-$version.zip"
  rm -f "$zip"
  ditto -c -k --norsrc --keepParent "$app" "$zip"
  echo "Packed $zip"
  scripts/make-dmg.sh "$app" "dist/Reef-$version.dmg"
fi
