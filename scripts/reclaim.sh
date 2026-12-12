#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${ROOT_DIR}/scripts/lib/ui.sh"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
source "${ROOT_DIR}/scripts/lib/microvm.sh"
if [[ -n "${TUNLET_INSTALL_ROOT:-}" ]]; then
  RESTORE_COMMAND="tunlet install"
else
  RESTORE_COMMAND="./tunlet setup"
fi
DRY_RUN=0
ASSUME_YES=0
ORIGINAL_ARGS=("$0" "$@")

usage() {
  if [[ "${TUNLET_LANG}" == "en" ]]; then
    cat <<'USAGE'
Usage: tunlet reclaim [options]

Remove the Tunlet runtime image and transient data while preserving the
installed command, server, username, and Keychain credentials.

Options:
  --dry-run   Show what would be removed
  --yes       Skip confirmation
  -h, --help  Show this help
USAGE
  else
    cat <<'USAGE'
用法：tunlet reclaim [选项]

删除 Tunlet 运行镜像和临时数据，保留命令、服务器、账号和钥匙串密码。

选项：
  --dry-run   仅显示清理范围
  --yes       跳过确认
  -h, --help  显示帮助
USAGE
  fi
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --yes) ASSUME_YES=1 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      tunlet_ui_error "未知选项：$1" "Unknown option: $1"
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if [[ "${DRY_RUN}" != 1 ]]; then
  source "${ROOT_DIR}/scripts/lib/state-lock.sh"
  tunlet_state_lock "${ORIGINAL_ARGS[@]}"
fi
tunlet_ui_title "清理运行空间" "Reclaim runtime space"
printf '%s\n' "$(tunlet_text '将删除以下 Tunlet 运行数据：' 'The following Tunlet runtime data will be removed:')"
printf '  - MicroVM: %s\n' "${VM_RUNTIME_DIR}"
printf '%s\n' "$(tunlet_text '  - 会话令牌和虚拟机日志' '  - Session token and VM log')"
echo
tunlet_ui_note "命令、服务器、账号和钥匙串密码将保留。" \
  "The command, server, username, and Keychain passwords will remain."

if [[ "${DRY_RUN}" == 1 ]]; then
  echo
  tunlet_ui_note "当前仅为预览，没有删除任何内容。" \
    "Dry run only. Nothing was removed."
  exit 0
fi

if [[ "${ASSUME_YES}" != 1 ]]; then
  read -r -p "$(tunlet_ui_prompt '输入 RECLAIM 继续：' 'Type RECLAIM to continue: ')" confirmation
  [[ "${confirmation}" == "RECLAIM" ]] || {
    tunlet_ui_note "已取消。" "Cancelled."
    exit 0
  }
fi

tunlet_vm_stop
rm -rf -- "${VM_RUNTIME_DIR}"
rm -f -- "${VM_LOG_FILE}" "${STATE_DIR}/helper-token"

tunlet_ui_ok "运行空间已清理。" "Runtime space reclaimed."
tunlet_ui_note "下次连接前请运行：${RESTORE_COMMAND}" \
  "Before the next connection, run: ${RESTORE_COMMAND}"
