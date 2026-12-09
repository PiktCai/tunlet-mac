#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/core/scripts/lib" "$work/existing/state/microvm"
cp "$ROOT/scripts/gui-setup.sh" "$work/core/scripts/"
cp "$ROOT/scripts/lib/setup-progress.sh" "$work/core/scripts/lib/"
printf '%s\n' 'tunlet_state_lock() { :; }' > "$work/core/scripts/lib/state-lock.sh"
printf '%s\n' 'tunlet_vm_running() { return 1; }' > "$work/core/scripts/lib/microvm.sh"
cat > "$work/core/scripts/setup.sh" <<'FIXTURE'
#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/lib/setup-progress.sh"
mkdir -p "$TUNLET_STATE_DIR/microvm" "$TUNLET_STATE_DIR/bin"
printf 'new kernel' > "$TUNLET_STATE_DIR/microvm/vmlinux"
printf 'new image' > "$TUNLET_STATE_DIR/microvm/rootfs.sqsh"
printf '#!/bin/sh\n' > "$TUNLET_STATE_DIR/bin/tunlet-vm"
chmod +x "$TUNLET_STATE_DIR/bin/tunlet-vm"
tunlet_setup_event stage:assembling
if [[ "${FIXTURE_CANCEL:-0}" == 1 ]]; then touch "$TUNLET_SETUP_CANCEL_FILE"; fi
tunlet_check_setup_cancel
FIXTURE
chmod +x "$work/core/scripts/setup.sh"
export TUNLET_GUI_EVENTS=1 TUNLET_SETUP_CANCEL_FILE="$work/cancel"
state="$work/existing/state"
printf 'old image' > "$state/microvm/rootfs.sqsh"
printf 'account config' > "$state/server"
if FIXTURE_CANCEL=1 TUNLET_STATE_DIR="$state" bash "$work/core/scripts/gui-setup.sh"; then exit 1; fi
[[ "$(cat "$state/microvm/rootfs.sqsh")" == 'old image' ]]
[[ "$(cat "$state/server")" == 'account config' ]]
[[ ! -d "$state/bin" ]]
[[ -z "$(find "$work/existing" -maxdepth 1 -name '.gui-*' -print)" ]]
rm "$work/cancel"
if FIXTURE_CANCEL=1 TUNLET_STATE_DIR="$work/fresh/state" bash "$work/core/scripts/gui-setup.sh"; then exit 1; fi
[[ ! -e "$work/fresh" ]]
rm "$work/cancel"
# A killed process may leave the old state in its transaction backup.
mv "$state" "$work/existing/.gui-previous.interrupted"
if FIXTURE_CANCEL=1 TUNLET_STATE_DIR="$state" bash "$work/core/scripts/gui-setup.sh"; then exit 1; fi
[[ -s "$state/microvm/rootfs.sqsh" && -s "$state/server" ]] || {
  echo 'Interrupted setup did not recover its previous state' >&2; exit 1
}
[[ "$(cat "$state/microvm/rootfs.sqsh")" == 'old image' ]] || exit 1
[[ "$(cat "$state/server")" == 'account config' ]] || exit 1
[[ ! -e "$work/existing/.gui-previous.interrupted" ]] || exit 1
rm "$work/cancel"
TUNLET_STATE_DIR="$state" bash "$work/core/scripts/gui-setup.sh"
[[ "$(cat "$state/microvm/rootfs.sqsh")" == 'new image' ]]
[[ "$(cat "$state/server")" == 'account config' ]]
[[ -z "$(find "$work/existing" -maxdepth 1 -name '.gui-*' -print)" ]]
# Simulate a long download and cancellation while its subprocess is still live.
source "$ROOT/scripts/lib/setup-progress.sh"
cat > "$work/download" <<'MOCK'
#!/bin/sh
printf 'partial data' > "$1"
exec sleep 30
MOCK
chmod +x "$work/download"
( sleep 0.2; touch "$TUNLET_SETUP_CANCEL_FILE" ) &
started="$(date +%s)"
set +e
( tunlet_progress_download client official 100 "$work/part" "$work/download" "$work/part" ) >"$work/progress"
result=$?
set -e
[[ "$result" == 130 ]]
[[ $(( $(date +%s) - started )) -lt 5 ]]
grep -q '^TUNLET_SETUP:download:client:official:' "$work/progress"
grep -q '^TUNLET_SETUP:stage:cancelled' "$work/progress"
echo 'GUI staging transaction, transfer cancellation and cleanup passed.'
