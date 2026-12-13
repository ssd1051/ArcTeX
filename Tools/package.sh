#!/bin/bash
# Make both archives from the same committed snapshot. Keep credentials, local
# changes, generated files and old builds out of the release.
set -euo pipefail
source "$(dirname "$0")/external.sh"
cd "$project_root"
if [[ ! -d .git && ! -f .git ]] || ! git rev-parse --verify HEAD >/dev/null 2>&1; then
    echo "Packaging needs a Git checkout with a committed revision." >&2
    exit 1
fi
revision="$(git rev-parse HEAD)"
stage="$(mktemp -d "$build/delivery.XXXXXXXX")"
trap 'find "$stage" -depth -delete' EXIT
mkdir -p Release "$stage/source"
git archive "$revision" | tar -xf - -C "$stage/source"
cd "$stage/source"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "Invalid version in Info.plist." >&2; exit 1; }
app="ArcTeX-$version-Mac-$(uname -m)"
src="ArcTeX-$version-Source"
mkdir "$stage/$app"
./build.sh
ditto Build/ArcTeX.app "$stage/$app/ArcTeX.app"
cp README.md README.zh-CN.md "$stage/$app/"
ditto docs "$stage/$app/docs"
ditto -c -k --norsrc --keepParent "$stage/$app" "$stage/$app.zip"
ditto -x -k "$stage/$app.zip" "$stage/verify"
codesign --verify --deep --strict "$stage/verify/$app/ArcTeX.app"
Tests/Branding.sh "$stage/verify/$app/ArcTeX.app"
cmp Info.plist "$stage/verify/$app/ArcTeX.app/Contents/Info.plist"
cd "$project_root"
git archive --format=zip --prefix="$src/" -o "$stage/$src.zip" "$revision"
for name in "$app" "$src"; do
    unzip -tq "$stage/$name.zip"
    mv -f "$stage/$name.zip" "Release/$name.zip"
done
echo "Packaged $revision in Release/"
