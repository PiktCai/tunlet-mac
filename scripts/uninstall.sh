#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${ROOT_DIR}/scripts/lib/ui.sh"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
source "${ROOT_DIR}/scripts/lib/microvm.sh"
EXPECTED_INSTALL_ROOT="${HOME}/Library/Application Support/Tunlet"
INSTALL_ROOT="${TUNLET_INSTALL_ROOT:-}"
LAUNCHER_PATH="${HOME}/.local/bin/tunlet"
INSTALLED_MODE=0
if [[ "${INSTALL_ROOT}" == "${EXPECTED_INSTALL_ROOT}" && \
      "${ROOT_DIR}" == "${EXPECTED_INSTALL_ROOT}/app" && \
      "${STATE_DIR}" == "${EXPECTED_INSTALL_ROOT}/state" ]]; then
  INSTALLED_MODE=1
fi
CREDENTIAL_HELPER="${STATE_DIR}/bin/tunlet-credentials"
CREDENTIAL_SERVICE="io.github.piktcai.tunlet.credentials"
DRY_RUN=0
ASSUME_YES=0
ORIGINAL_ARGS=("$0" "$@")

usage() {
  if [[ "${TUNLET_LANG}" == "en" ]]; then
    cat <<'USAGE'
Usage: tunlet uninstall [options]

Remove Tunlet's command, application, runtime and local state.

Options:
  --dry-run          Show what would be removed
  --yes              Skip confirmation
  -h, --help         Show this help
USAGE
  else
    cat <<'USAGE'
用法：tunlet uninstall [选项]

删除 Tunlet 命令、程序、运行镜像和本地状态。

选项：
  --dry-run          仅显示卸载范围
  --yes              跳过确认
  -h, --help         显示帮助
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

[[ "$(uname -s)" == "Darwin" ]] || {
  tunlet_ui_error "该脚本需要 macOS。" "This script requires macOS."
  exit 1
}

if [[ "${DRY_RUN}" != 1 ]]; then
  source "${ROOT_DIR}/scripts/lib/state-lock.sh"
  tunlet_state_lock "${ORIGINAL_ARGS[@]}"
fi
tunlet_ui_title "卸载" "Uninstall"
printf '%s\n' "$(tunlet_text '将删除以下内容：' 'The following items will be removed:')"
printf '  - MicroVM: %s\n' "${VM_RUNTIME_DIR}"
printf '%s\n' "$(tunlet_text "  - 本地状态：${STATE_DIR}" "  - Local state: ${STATE_DIR}")"
printf '%s\n' "$(tunlet_text '  - Tunlet 保存到 macOS 钥匙串的密码' '  - Passwords saved by Tunlet in macOS Keychain')"
if [[ "${INSTALLED_MODE}" == 1 ]]; then
  printf '%s\n' "$(tunlet_text "  - 已安装程序：${INSTALL_ROOT}" "  - Installed application: ${INSTALL_ROOT}")"
  printf '%s\n' "$(tunlet_text "  - 命令：${LAUNCHER_PATH}" "  - Command: ${LAUNCHER_PATH}")"
fi

if [[ "${DRY_RUN}" == 1 ]]; then
  echo
  tunlet_ui_note "当前仅为预览，没有删除任何内容。" \
    "Dry run only. Nothing was removed."
  exit 0
fi

if [[ "${ASSUME_YES}" != 1 ]]; then
  read -r -p "$(tunlet_ui_prompt '输入 DELETE 继续：' 'Type DELETE to continue: ')" confirmation
  [[ "${confirmation}" == "DELETE" ]] || {
    tunlet_ui_note "已取消。" "Cancelled."
    exit 0
  }
fi

tunlet_vm_stop

credential_cleanup_failed() {
  tunlet_ui_error "无法确认钥匙串密码已删除，已保留程序和本地状态。请检查钥匙串权限后重试。" \
    "Could not confirm Keychain cleanup. Application and state retained. Check permissions and retry."
  exit 1
}
if [[ -x "${CREDENTIAL_HELPER}" ]]; then
  "${CREDENTIAL_HELPER}" delete-all || credential_cleanup_failed
elif command -v security >/dev/null 2>&1; then
  # macOS security returns 44 for errSecItemNotFound. Any other error
  # (e.g. denied access) must leave the uninstaller available for retry.
  while true; do
    if security delete-generic-password -s "${CREDENTIAL_SERVICE}" >/dev/null 2>&1; then
      continue
    else
      [[ "$?" == 44 ]] || credential_cleanup_failed
      break
    fi
  done
else
  credential_cleanup_failed
fi

if [[ "${STATE_DIR}" == "${ROOT_DIR}/.local" || \
      ( "${INSTALLED_MODE}" == 1 && "${STATE_DIR}" == "${INSTALL_ROOT}/state" ) ]]; then
  rm -rf -- "${STATE_DIR}"
fi

if [[ "${INSTALLED_MODE}" == 1 ]]; then
  if [[ -f "${LAUNCHER_PATH}" ]] && \
     grep -Fqx '# Managed by Tunlet' "${LAUNCHER_PATH}"; then
    rm -f -- "${LAUNCHER_PATH}"
  fi
  cd "${HOME}"
  rm -rf -- "${INSTALL_ROOT}"
  tunlet_ui_ok "Tunlet 已卸载。" "Tunlet was removed."
else
  tunlet_ui_ok "运行数据已删除。" "Runtime data was removed."
  tunlet_ui_note "源码目录仍然保留。" "The source tree remains installed."
fi
