#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/../Tools/external.sh"
tmp="$(mktemp -d "$TMPDIR/FolioSample.XXXXXXXX")"
trap 'find "$tmp" -depth -delete' EXIT
dest=${1:-}
if [[ -n "$dest" && "$dest" != /* ]]; then dest="$PWD/$dest"; fi
cd "$project_root/Resources/Example"
test -s figures/prism.pdf
pdfinfo figures/prism.pdf | grep -Eq '^Pages:[[:space:]]+1$'
tectonic --untrusted --outdir "$tmp" main.tex
pdfinfo "$tmp/main.pdf" | grep -Eq '^Pages:[[:space:]]+1$'
pdftotext "$tmp/main.pdf" "$tmp/main.txt"
for phrase in "The Geometry of Light" "Refraction" "Dispersion" "Figure 1"; do
  grep -Fq "$phrase" "$tmp/main.txt"
done
pdftoppm -scale-to 1180 -png -singlefile "$tmp/main.pdf" "$tmp/preview"
test -s "$tmp/preview.png"
if [[ -n "$dest" ]]; then
    [[ ! -L "$dest" && ! -d "$dest" ]] || { echo "Choose an output file, not a folder or link." >&2; exit 1; }
    cp "$tmp/preview.png" "$dest"
fi
printf '%s\n' 'PASS  Example article compiled and rendered on one PDF page'
