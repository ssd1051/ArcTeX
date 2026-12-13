#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/external.sh"
cd "$project_root"
work="$(mktemp -d "$PWD/Build/artwork.XXXXXXXX")"
icons="$work/ArcTeX.iconset"
mkdir "$icons"
for side in 16 32 128 256 512; do
    base="$icons/icon_$side"x"$side"
    sips -z "$side" "$side" Tools/ArcTeX.png --out "$base.png" >/dev/null
    sips -z "$((side * 2))" "$((side * 2))" Tools/ArcTeX.png --out "$base@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$work/ArcTeX.icns"
mv "$work/ArcTeX.icns" Resources/ArcTeX.icns
