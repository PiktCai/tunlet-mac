#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
export TUNLET_STATE_DIR="$HOME/Library/Application Support/Tunlet/state"
root="$(dirname "$TUNLET_STATE_DIR")"
proxy="$HOME/Library/Application Support/TunletGUI"
mkdir -p "$work/core/scripts/lib" "$work/core/bundled-bin" "$TUNLET_STATE_DIR/microvm" "$root/.gui-setup.fixture" "$root/app" "$proxy"
cp "$ROOT/scripts/gui-uninstall.sh" "$work/core/scripts/"
printf 'tunlet_state_lock() { :; }\n' > "$work/core/scripts/lib/state-lock.sh"
cat > "$work/core/scripts/stop.sh" <<'MOCK'
#!/bin/sh
[ "${FAIL_STOP:-0}" = 0 ]
MOCK
cat > "$work/core/bundled-bin/tunlet-credentials" <<'MOCK'
#!/bin/sh
[ "$1" = delete-all ] && [ "${FAIL_KEYCHAIN:-0}" = 0 ]
MOCK
chmod +x "$work/core/bundled-bin/tunlet-credentials"
printf 'runtime' > "$TUNLET_STATE_DIR/microvm/rootfs.sqsh"
printf 'other app' > "$root/app/keep"
printf 'unrelated' > "$HOME/keep"
run() { bash "$work/core/scripts/gui-uninstall.sh"; }
# Pending restoration, a failed stop, or denied Keychain access must preserve files.
touch "$proxy/gui-proxy-lease.json"
if run; then exit 1; fi
test -f "$TUNLET_STATE_DIR/microvm/rootfs.sqsh"
rm "$proxy/gui-proxy-lease.json"
if FAIL_STOP=1 run; then exit 1; fi
test -f "$TUNLET_STATE_DIR/microvm/rootfs.sqsh"
if FAIL_KEYCHAIN=1 run; then exit 1; fi
test -f "$TUNLET_STATE_DIR/microvm/rootfs.sqsh"
if TUNLET_STATE_DIR="$HOME" run; then exit 1; fi
test -f "$HOME/keep"
# Do not erase the CLI's migration record for a legacy container.
touch "$TUNLET_STATE_DIR/legacy-container-runtime"
if run; then echo 'Legacy migration marker was discarded' >&2; exit 1; fi
test -f "$TUNLET_STATE_DIR/legacy-container-runtime" || exit 1
test -f "$TUNLET_STATE_DIR/microvm/rootfs.sqsh" || exit 1
rm "$TUNLET_STATE_DIR/legacy-container-runtime"
run
test ! -e "$TUNLET_STATE_DIR"
test ! -e "$root/.gui-setup.fixture"
test -f "$root/app/keep"
test -f "$HOME/keep"
test ! -e "$proxy"
echo 'GUI uninstall boundaries, proxy recovery and failure handling passed.'
