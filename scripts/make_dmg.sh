#!/bin/bash
# Packs build/Kandinsky Upscaler.app into build/Kandinsky-Upscaler-<version>.dmg: the app, a link to
# /Applications for drag-and-drop installation, the app's licence (MIT) and the third-party notices
# (the licence texts themselves are inside the app, in Contents/Resources/Licenses). Run scripts/build_app.sh first.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Kandinsky Upscaler.app"
[ -d "$APP" ] || { echo "Build the app first: scripts/build_app.sh" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
DMG="build/Kandinsky-Upscaler-$VERSION.dmg"

# Staged outside iCloud Drive, without extended attributes, so the copy inside the image
# keeps a valid signature and carries nothing from this Mac.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/Kandinsky Upscaler"
ditto --noextattr --norsrc "$APP" "$WORK/Kandinsky Upscaler/Kandinsky Upscaler.app"
codesign --verify --deep --strict "$WORK/Kandinsky Upscaler/Kandinsky Upscaler.app"
ln -s /Applications "$WORK/Kandinsky Upscaler/Applications"
cp -X LICENSE "$WORK/Kandinsky Upscaler/LICENSE.txt"
cp -X "$APP/Contents/Resources/Licenses/THIRD-PARTY-NOTICES.txt" "$WORK/Kandinsky Upscaler/THIRD-PARTY-NOTICES.txt"

rm -f "$DMG"
hdiutil create -quiet -volname "Kandinsky Upscaler $VERSION" -srcfolder "$WORK/Kandinsky Upscaler" \
    -fs APFS -format ULFO -ov "$WORK/Kandinsky Upscaler.dmg"
mv "$WORK/Kandinsky Upscaler.dmg" "$DMG"
hdiutil verify -quiet "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
