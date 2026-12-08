#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:-$ROOT/.local/dist/Tunlet.dmg}"
[[ "$(uname -s)" == Darwin ]] || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/stage" "$(dirname "$OUTPUT")"
if [[ $# -ge 2 ]]; then
  ditto "$2" "$work/stage/Tunlet.app"
else
  bash "$ROOT/scripts/build-gui.sh" "$work/stage/Tunlet.app"
fi
codesign --verify --deep --strict "$work/stage/Tunlet.app"
swiftc -module-cache-path "$work/cache" "$ROOT/scripts/draw-dmg-arrow.swift" -O -o "$work/draw-arrow"
"$work/draw-arrow" "$work/background.png"
# Ephemeral build-only dependency; end users do not need Python or uv.
uv run --no-cache --with dmgbuild==1.6.7 dmgbuild -s "$ROOT/scripts/gui-dmg-layout.py" \
  -D "app=$work/stage/Tunlet.app" -D "background=$work/background.png" Tunlet "$work/Tunlet.dmg"
hdiutil verify "$work/Tunlet.dmg"
mv -f "$work/Tunlet.dmg" "$OUTPUT"
echo "$OUTPUT"
