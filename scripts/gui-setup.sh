#!/bin/bash
# GUI preparation is transactional: build in a sibling directory and publish
# only after all downloads, verification and assembly have completed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="${TUNLET_STATE_DIR:?Missing GUI state directory}"
source "$ROOT/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"
source "$ROOT/scripts/lib/setup-progress.sh"
source "$ROOT/scripts/lib/microvm.sh"
parent="$(dirname "$STATE_DIR")"
parent_created=0
[[ -d "$parent" ]] || parent_created=1
mkdir -p "$parent"
# A hard interruption can occur between the two renames at commit. Recover
# a unique saved state before inspecting or creating replacement runtime data.
if [[ ! -e "$STATE_DIR" && ! -L "$STATE_DIR" ]]; then
  shopt -s nullglob
  previous=("$parent"/.gui-previous.*)
  shopt -u nullglob
  if [[ "${#previous[@]}" -gt 0 ]]; then
    if [[ "${#previous[@]}" != 1 || ! -d "${previous[0]}" || -L "${previous[0]}" ]]; then
      echo 'Cannot safely recover previous GUI state; inspect the setup backups.' >&2
      exit 1
    fi
    mv -- "${previous[0]}" "$STATE_DIR"
  fi
fi
tunlet_vm_running && { echo 'Stop the current session first.' >&2; exit 1; }
stage="$(mktemp -d "$parent/.gui-setup.XXXXXX")"
backup=""
cleanup() {
  if [[ -n "$backup" && -d "$backup" && ! -e "$STATE_DIR" ]]; then mv "$backup" "$STATE_DIR"; fi
  [[ -z "$stage" ]] || rm -rf -- "$stage"
  [[ "$parent_created" != 1 ]] || rmdir "$parent" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -d "$STATE_DIR" ]]; then
  cp -a "$STATE_DIR/." "$stage/"
  rm -rf -- "$stage/microvm" "$stage/.microvm.previous"
fi
tunlet_check_setup_cancel
env -u TUNLET_OPERATION_LOCK_PATH TUNLET_STATE_DIR="$stage" TUNLET_LANG=en \
  "$ROOT/scripts/setup.sh" "$@"
tunlet_check_setup_cancel
[[ -s "$stage/microvm/vmlinux" && -s "$stage/microvm/rootfs.sqsh" && -x "$stage/bin/tunlet-vm" ]] || exit 1
tunlet_setup_event 'stage:committing'
tunlet_check_setup_cancel
# The brief atomic replacement is a non-cancellable commit point.
if [[ -d "$STATE_DIR" ]]; then
  backup="$(mktemp -d "$parent/.gui-previous.XXXXXX")"
  rmdir "$backup"
  mv "$STATE_DIR" "$backup"
fi
if ! mv "$stage" "$STATE_DIR"; then exit 1; fi
stage=""
[[ -z "$backup" ]] || rm -rf -- "$backup"
backup=""
tunlet_setup_event 'stage:complete'
