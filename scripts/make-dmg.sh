#!/bin/bash
# Packs a built app into a disk image: scripts/make-dmg.sh <app> <output.dmg>
set -euo pipefail
app="$1"; out="$2"
work=$(mktemp -d)
mkdir "$work/root"
ditto --norsrc "$app" "$work/root/Reef.app"
ln -s /Applications "$work/root/Applications"
cp "$app/Contents/Resources/AppIcon.icns" "$work/root/.VolumeIcon.icns"
hdiutil create -quiet -volname Reef -srcfolder "$work/root" -fs HFS+ -format UDRW "$work/rw.dmg"
mkdir "$work/mnt"
hdiutil attach -quiet -nobrowse -mountpoint "$work/mnt" "$work/rw.dmg"
# Marks the volume as having its own icon.
xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$work/mnt" || true
hdiutil detach -quiet "$work/mnt"
rm -f "$out"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$out"
rm -rf "$work"
echo "Packed $out"
