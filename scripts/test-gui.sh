#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$work/cache" "$ROOT/Sources/TunletGUI/GUIEvent.swift" "$ROOT/tests/GUIEventTests.swift" -o "$work/events"
"$work/events"
swiftc -module-cache-path "$work/cache" "$ROOT/Sources/TunletGUI/SystemProxy.swift" "$ROOT/tests/ProxyPolicyTests.swift" -o "$work/proxy"
"$work/proxy"
output="$(TUNLET_STATE_DIR="$work/state" TUNLET_RUNTIME=microvm TUNLET_GUI_EVENTS=1 "$ROOT/tunlet" --lang en status)"
grep -qx 'TUNLET_STATUS:stopped' <<< "$output"
output="$(TUNLET_STATE_DIR="$work/state" TUNLET_RUNTIME=microvm "$ROOT/tunlet" --lang en status)"
if grep -q '^TUNLET_STATUS:' <<< "$output"; then exit 1; fi
echo 'GUI CLI protocol tests passed.'
bash "$ROOT/scripts/test-gui-flow.sh"

swiftc -module-cache-path "$work/cache" "$ROOT/Sources/TunletGUI/SetupProgress.swift" "$ROOT/tests/SetupProgressTests.swift" -o "$work/setup-progress"
"$work/setup-progress"
bash "$ROOT/scripts/test-gui-setup.sh"

bash "$ROOT/scripts/test-gui-uninstall.sh"
