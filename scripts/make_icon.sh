#!/bin/bash
# Draws the app icon (scripts/make_icon.swift) and packs it into Resources/AppIcon.icns.
# The 1024 px master is kept in Design/AppIcon-1024.png. The iconset is built in a folder that is
# removed when the script ends.
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p Design Resources
swift scripts/make_icon.swift Design/AppIcon-1024.png

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Design/AppIcon-1024.png --out "$SET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Design/AppIcon-1024.png --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
