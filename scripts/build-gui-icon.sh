#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ $# == 1 ]] || { echo 'Usage: build-gui-icon.sh <output.icns>' >&2; exit 2; }
output="$1"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$work/cache" "$ROOT/scripts/draw-gui-icon.swift" -O -o "$work/draw"
"$work/draw" "$work/icon.png"
mkdir "$work/Tunlet.iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$work/icon.png" --out "$work/Tunlet.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$work/icon.png" --out "$work/Tunlet.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/Tunlet.iconset" -o "$output"
