#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../Tools/external.sh"
cd "$project_root"
contents="$PWD"
if [[ $# -gt 0 ]]; then
    contents="$1/Contents"
    test -x "$contents/MacOS/ArcTeX"
fi
expect_key() {
    local found
    found="$(plutil -extract "$1" raw "$contents/Info.plist")"
    if [[ "$found" != "$2" ]]; then
        echo "$1 expected $2, found $found" >&2
        exit 1
    fi
}
expect_key CFBundleDisplayName ArcTeX
expect_key CFBundleName ArcTeX
expect_key CFBundleExecutable ArcTeX
expect_key CFBundleIdentifier com.arctex.editor
expect_key CFBundleDevelopmentRegion en
expect_key CFBundleLocalizations.0 en
expect_key CFBundleLocalizations.1 zh-Hans
expect_key CFBundleIconFile ArcTeX.icns
for language in en zh-Hans; do
    strings="$contents/Resources/$language.lproj/InfoPlist.strings"
    plutil -lint "$strings" >/dev/null
    grep -q 'NSAppleEventsUsageDescription' "$strings"
done
icon="$contents/Resources/ArcTeX.icns"
[[ ! -e "$contents/Resources/AppIcon.icns" ]]
cmp Resources/ArcTeX.icns "$icon"
out="$(mktemp -d "$PWD/Build/icon-check.XXXXXXXX")"
trap 'find "$out" -depth -delete' EXIT
iconutil -c iconset "$icon" -o "$out/ArcTeX.iconset"
for side in 16 32 128 256 512; do
    base="$out/ArcTeX.iconset/icon_$side"x"$side"
    test -s "$base.png"
    test -s "$base@2x.png"
done
echo "ArcTeX branding verified"
