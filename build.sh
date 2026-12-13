#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/Tools/external.sh"
cd "$project_root"
app="$PWD/Build/ArcTeX.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plutil -lint Info.plist
cp Info.plist "$app/Contents/Info.plist"
cp -RX Resources/ "$app/Contents/Resources/"
Tools/compiler.sh -O -whole-module-optimization -warnings-as-errors Sources/*/*.swift \
   -file-prefix-map "$project_root=." -debug-prefix-map "$project_root=." \
   -module-name ArcTeX -o "$app/Contents/MacOS/ArcTeX"
if LC_ALL=C grep -aFq -- "$project_root/" "$app/Contents/MacOS/ArcTeX"; then
    echo "The executable contains the checkout path. Keep Swift source paths relative." >&2
    exit 1
fi
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
Tests/Branding.sh "$app"
echo "$app"
