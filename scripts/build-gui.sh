#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:-$ROOT/.local/gui/Tunlet.app}"
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS is required.' >&2; exit 1; }
cache="$(mktemp -d)"
trap 'rm -rf "$cache"' EXIT
mkdir -p "$OUTPUT/Contents/MacOS"
core="$OUTPUT/Contents/Resources/core"
mkdir -p "$core/bundled-bin"
for item in tunlet LICENSE NOTICE.md; do cp "$ROOT/$item" "$core/"; done
mkdir -p "$core/scripts" "$core/Sources"
for script in gui-uninstall.sh gui-setup.sh start.sh stop.sh setup.sh setup-microvm.sh assemble-rootfs.sh build-credentials.sh build-vm-runner.sh credentials.sh reclaim.sh uninstall.sh; do
  cp "$ROOT/scripts/$script" "$core/scripts/"
done
cp -R "$ROOT/scripts/lib" "$core/scripts/"
cp -R "$ROOT/Sources/TunletVM" "$ROOT/Sources/TunletCredentials" "$core/Sources/"
# Build the signed native components in temporary state, then package the results.
TUNLET_STATE_DIR="$cache/state" bash "$ROOT/scripts/build-credentials.sh"
TUNLET_STATE_DIR="$cache/state" bash "$ROOT/scripts/build-vm-runner.sh"
install -m 0755 "$cache/state/bin/tunlet-credentials" "$core/bundled-bin/"
install -m 0755 "$cache/state/bin/tunlet-vm" "$core/bundled-bin/"
bash "$ROOT/scripts/bundle-gui-tools.sh" "$core/tools"
# Homebrew binaries are built against a host OS. Advertise their actual minimum.
minimum="$(
  { printf '15.0\n'; for binary in "$core"/tools/bin/* "$core"/tools/lib/*; do
      vtool -show-build "$binary" | awk '$1=="minos" {print $2}'
    done; } | awk -F. '{n=$1*1000000+$2*1000+$3; if(n>max){max=n;version=$0}} END{print version}'
)"
bash "$ROOT/scripts/build-gui-icon.sh" "$OUTPUT/Contents/Resources/Tunlet.icns"
cat > "$OUTPUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Tunlet</string>
<key>CFBundleIdentifier</key><string>io.github.piktcai.tunlet.gui</string>
<key>CFBundleName</key><string>Tunlet</string>
<key>CFBundleIconFile</key><string>Tunlet.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.11</string>
<key>CFBundleVersion</key><string>12</string>
<key>LSMinimumSystemVersion</key><string>$minimum</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -parse-as-library -target "$(uname -m)-apple-macos15.0" -module-cache-path "$cache" -O "$ROOT"/Sources/TunletGUI/*.swift -o "$OUTPUT/Contents/MacOS/Tunlet"
codesign --force --sign - "$OUTPUT"
echo "$OUTPUT"
