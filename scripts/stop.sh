#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${ROOT_DIR}/scripts/lib/ui.sh"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
TOKEN_FILE="${STATE_DIR}/helper-token"
source "${ROOT_DIR}/scripts/lib/microvm.sh"
source "${ROOT_DIR}/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"

if [[ -f "${TOKEN_FILE}" ]]; then
  source "${ROOT_DIR}/scripts/lib/helper.sh"
  tunlet_helper disconnect 5 "$(<"$TOKEN_FILE")" >/dev/null 2>&1 || true
fi

tunlet_vm_stop
rm -f -- "${TOKEN_FILE}"
tunlet_ui_ok "Tunlet 已停止。" "Tunlet stopped."
