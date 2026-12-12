#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tunlet-lifecycle-test.XXXXXX")"
trap 'rm -rf -- "$STATE_DIR"' EXIT
source "${ROOT_DIR}/scripts/lib/ui.sh"
source "${ROOT_DIR}/scripts/lib/microvm.sh"

# A stale PID that belongs to a live unrelated process must never be signalled.
printf '%s\n' "$$" > "$VM_PID_FILE"
if tunlet_vm_running; then
  echo 'Accepted an unrelated process as the VM' >&2
  exit 1
fi
tunlet_vm_stop
[[ ! -f "$VM_PID_FILE" ]]

mkdir -p "$VM_RUNTIME_DIR" "$STATE_DIR/bin"
printf image > "$VM_RUNTIME_DIR/rootfs.sqsh"
printf kernel > "$VM_RUNTIME_DIR/vmlinux"
printf account > "$STATE_DIR/username"
printf token > "$STATE_DIR/helper-token"
printf helper > "$STATE_DIR/bin/tunlet-credentials"

printf 'NO\n' | TUNLET_STATE_DIR="$STATE_DIR" "$ROOT_DIR/tunlet" reclaim >/dev/null
TUNLET_STATE_DIR="$STATE_DIR" bash "$ROOT_DIR/scripts/reclaim.sh" --dry-run >/dev/null
[[ -f "$VM_RUNTIME_DIR/rootfs.sqsh" && -f "$STATE_DIR/helper-token" ]]
TUNLET_STATE_DIR="$STATE_DIR" bash "$ROOT_DIR/scripts/reclaim.sh" --yes >/dev/null
[[ ! -e "$VM_RUNTIME_DIR" && ! -e "$STATE_DIR/helper-token" ]]
[[ "$(<"$STATE_DIR/username")" == account ]]
[[ "$(<"$STATE_DIR/bin/tunlet-credentials")" == helper ]]
status="$(TUNLET_STATE_DIR="$STATE_DIR" "$ROOT_DIR/tunlet" --lang en status)"
[[ "$status" == *'MicroVM: stopped'* ]]

# A concurrent mutation must fail before removing any runtime files.
lock_state="$STATE_DIR/locked-state"
mkdir -p "$lock_state/microvm"
printf image > "$lock_state/microvm/rootfs.sqsh"
printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' \
  'STATE_DIR="$1"' 'source "$2/scripts/lib/state-lock.sh"' \
  'tunlet_state_lock "$0" "$@"' 'touch "$STATE_DIR/ready"' \
  'for attempt in {1..100}; do [[ ! -f "$STATE_DIR/release" ]] || exit 0; sleep 0.1; done' \
  'exit 1' > "$STATE_DIR/hold-lock.sh"
bash "$STATE_DIR/hold-lock.sh" "$lock_state" "$ROOT_DIR" &
lock_pid=$!
for attempt in {1..50}; do [[ ! -f "$lock_state/ready" ]] || break; sleep 0.1; done
[[ -f "$lock_state/ready" ]]
if TUNLET_STATE_DIR="$lock_state" bash "$ROOT_DIR/scripts/reclaim.sh" --yes > "$STATE_DIR/lock-refusal" 2>&1; then
  touch "$lock_state/release"
  wait "$lock_pid"
  echo 'Concurrent mutation ignored the state lock' >&2
  exit 1
fi
[[ -f "$lock_state/microvm/rootfs.sqsh" ]]
touch "$lock_state/release"
wait "$lock_pid"
TUNLET_STATE_DIR="$lock_state" bash "$ROOT_DIR/scripts/reclaim.sh" --yes >/dev/null
[[ ! -e "$lock_state/microvm" ]]

if [[ "$(uname -s)" == Darwin ]]; then
  # Exercise real source-mode path guards with an isolated checkout. A fixture
  # helper records Keychain deletion without touching the user's real Keychain.
  checkout="$STATE_DIR/checkout"
  mkdir -p "$checkout/scripts/lib" "$checkout/.local/bin" "$checkout/.local/microvm"
  cp "$ROOT_DIR/scripts/uninstall.sh" "$checkout/scripts/"
  cp "$ROOT_DIR/scripts/lib/ui.sh" "$ROOT_DIR/scripts/lib/microvm.sh" \
    "$ROOT_DIR/scripts/lib/state-lock.sh" "$checkout/scripts/lib/"
  printf keep > "$checkout/unrelated-file"
  printf 'NO\n' | bash "$checkout/scripts/uninstall.sh" >/dev/null
  printf '%s\n' '#!/bin/sh' 'exit 1' > "$checkout/.local/bin/tunlet-credentials"
  chmod +x "$checkout/.local/bin/tunlet-credentials"
  if bash "$checkout/scripts/uninstall.sh" --yes >/dev/null 2>&1; then exit 1; fi
  [[ -x "$checkout/.local/bin/tunlet-credentials" ]]
  printf image > "$checkout/.local/microvm/rootfs.sqsh"
  printf '%s\n' '#!/bin/sh' '[ "$1" = delete-all ] || exit 1' \
    'printf deleted > "${0%/*}/../../keychain-deleted"' > "$checkout/.local/bin/tunlet-credentials"
  chmod +x "$checkout/.local/bin/tunlet-credentials"
  TUNLET_STATE_DIR="$checkout/.local" bash "$checkout/scripts/uninstall.sh" --yes >/dev/null
  [[ ! -e "$checkout/.local" ]]
  [[ "$(<"$checkout/keychain-deleted")" == deleted ]]
  [[ "$(<"$checkout/unrelated-file")" == keep ]]
fi
echo 'Tunlet MicroVM lifecycle regression test passed.'
