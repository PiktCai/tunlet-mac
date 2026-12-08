#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${ROOT_DIR}/scripts/lib/ui.sh"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
TOKEN_FILE="${STATE_DIR}/helper-token"
CONTAINER_NAME="tunlet"
source "${ROOT_DIR}/scripts/lib/microvm.sh"
source "${ROOT_DIR}/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"

if [[ -f "${TOKEN_FILE}" ]]; then
  helper_token="$(cat "${TOKEN_FILE}")"
  curl --silent --max-time 5 \
    --request POST \
    --header "Authorization: Bearer ${helper_token}" \
    "http://127.0.0.1:54680/disconnect" >/dev/null 2>&1 || true
fi

if [[ "${TUNLET_RUNTIME:-container}" == microvm || -f "${VM_PID_FILE}" ]]; then
  tunlet_vm_stop
else
  container stop "${CONTAINER_NAME}" >/dev/null 2>&1 || true
fi
rm -f "${TOKEN_FILE}"

if [[ "${TUNLET_RUNTIME:-container}" != microvm ]] && command -v container >/dev/null 2>&1 && \
   [[ "$(container list --format json 2>/dev/null)" == "[]" ]]; then
  container system stop >/dev/null 2>&1 || true
fi
tunlet_ui_ok "Tunlet 已停止。" "Tunlet stopped."
