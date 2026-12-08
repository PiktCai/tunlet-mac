#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:-$ROOT/.local/dist/Tunlet.dmg}"
[[ "$(uname -s)" == Darwin ]] || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/stage" "$(dirname "$OUTPUT")"
bash "$ROOT/scripts/build-gui.sh" "$work/stage/Tunlet.app"
codesign --verify --deep --strict "$work/stage/Tunlet.app"
ln -s /Applications "$work/stage/Applications"
hdiutil create -volname Tunlet -srcfolder "$work/stage" -format UDZO -ov "$work/Tunlet.dmg"
hdiutil verify "$work/Tunlet.dmg"
mv -f "$work/Tunlet.dmg" "$OUTPUT"
echo "$OUTPUT"
