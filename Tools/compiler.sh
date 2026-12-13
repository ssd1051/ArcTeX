#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/external.sh"
flags=(-target "$(uname -m)-apple-macosx14.0" -swift-version 5 -module-cache-path "$build/Modules")
# Some Command Line Tools versions declare SwiftBridging twice. Hide the
# duplicate in a virtual file system overlay without modifying the SDK.
maps="$(xcode-select -p)/usr/include/swift"
if [[ -e "$maps/bridging.modulemap" && -e "$maps/module.modulemap" ]] && grep -q 'SwiftBridging' "$maps/module.modulemap"; then
    work="$(mktemp -d "$TMPDIR/modules.XXXXXXXX")"
    trap 'find "$work" -depth -delete' EXIT
    touch "$build/empty"
    overlay="$work/overlay.plist"
    plutil -create xml1 "$overlay"
    plutil -insert version -integer 0 "$overlay"
    plutil -insert roots -json '[{"type":"file"}]' "$overlay"
    plutil -insert roots.0.name -string "$maps/module.modulemap" "$overlay"
    plutil -insert roots.0.external-contents -string "$build/empty" "$overlay"
    plutil -convert json -o "$work/overlay.json" "$overlay"
    flags+=(-vfsoverlay "$work/overlay.json")
fi
xcrun swiftc "${flags[@]}" "$@" -larchive
