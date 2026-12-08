#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
source "${ROOT_DIR}/scripts/lib/ui.sh"
source "${ROOT_DIR}/scripts/lib/setup-progress.sh"
IMAGE_NAME="tunlet-runtime:local-arm64"
BUILD_BASE_IMAGE="rust:1-bookworm"
ATRUST_VERSION="2.5.16.20"
ATRUST_URL="https://atrustcdn.sangfor.com/standard/linux/${ATRUST_VERSION}/uos/arm64/aTrustInstaller_arm64.deb"
ATRUST_SHA256="c8c0c0add77c21abb72ae912b1ac01c2cad6cf0fc439a4b64545100153b0cf31"
TEMP_ROOT="${TMPDIR:-/tmp}"
TEMP_ROOT="${TEMP_ROOT%/}"
TEMP_DIR=""
STARTED_SYSTEM=0
BUILD_STARTED=0
BUILD_BASE_IMAGE_PRESENT=0
PACKAGE_PATH=""
BASE_DOWNLOAD_PID=""
TUNLET_RUNTIME="${TUNLET_RUNTIME:-microvm}"
MICROVM_ASSETS="${TUNLET_MICROVM_ASSETS:-}"
MICROVM_BASE_URL="https://github.com/PiktCai/tunlet-mac/releases/download/microvm-base-v2"
MICROVM_GITEE_URL="https://gitee.com/pikt/tunlet-mac/releases/download/microvm-base-v2"
# Pin the original GitHub release's manifest SHA-256, independently of either mirror.
MICROVM_MANIFEST_ARM64="7f23f6d91ca4f87de30db4b071800894a88c0ab88181b16fa4b3c6ae4c119a4b"
MICROVM_MANIFEST_AMD64="c0a72b95f830e1d2ee45c7123f47efc686b769b175e486100cc3bc5db35b397a"
if [[ -n "${TUNLET_INSTALL_ROOT:-}" ]]; then
  SETUP_COMMAND="tunlet install"
else
  SETUP_COMMAND="./tunlet setup"
fi

fail() {
  tunlet_ui_error "准备失败：$*" "Setup failed: $*"
  exit 1
}

print_completion() {
  echo
  if [[ -n "${TUNLET_INSTALL_ROOT:-}" ]]; then
    tunlet_ui_ok "准备完成。" "Setup complete."
    tunlet_ui_note "运行 tunlet start 开始连接。" "Run 'tunlet start' to connect."
  else
    tunlet_ui_ok "准备完成。" "Setup complete."
    tunlet_ui_note "运行 ./tunlet start 开始连接。" "Run './tunlet start' to connect."
  fi
}

cleanup() {
  # In a cancelled/failed GUI setup, stop and join all download workers before
  # deleting the shared temporary directory.
  if [[ -n "$BASE_DOWNLOAD_PID" ]]; then
    if [[ -n "${TUNLET_SETUP_CANCEL_FILE:-}" ]]; then touch "$TUNLET_SETUP_CANCEL_FILE"; fi
    wait "$BASE_DOWNLOAD_PID" 2>/dev/null || true
    BASE_DOWNLOAD_PID=""
  fi
  if [[ "${BUILD_STARTED}" == 1 ]]; then
    container builder stop >/dev/null 2>&1 || true
    container builder delete >/dev/null 2>&1 || true
    if [[ "${BUILD_BASE_IMAGE_PRESENT}" == 0 ]]; then
      container image delete --force "${BUILD_BASE_IMAGE}" >/dev/null 2>&1 || true
    fi
  fi
  if [[ "${STARTED_SYSTEM}" == 1 ]] &&
     [[ "$(container list --format json 2>/dev/null || true)" == "[]" ]]; then
    container system stop >/dev/null 2>&1 || true
  fi
  if [[ -n "${TEMP_DIR}" && "${TEMP_DIR}" == "${TEMP_ROOT}/tunlet-setup."* ]]; then
    rm -rf "${TEMP_DIR}"
  fi
}
trap cleanup EXIT INT TERM

[[ "$(uname -s)" == "Darwin" ]] || fail "$(tunlet_text '需要 macOS。' 'macOS is required.')"
case "$(uname -m)" in
  arm64) VM_ARCH=arm64 ;;
  x86_64) VM_ARCH=amd64 ;;
  *) fail "Unsupported host architecture" ;;
esac
macos_major="$(sw_vers -productVersion | cut -d. -f1)"
[[ "${macos_major}" =~ ^[0-9]+$ && "${macos_major}" -ge 13 ]] || \
  fail "$(tunlet_text '需要 macOS 13 或更高版本。' 'macOS 13 or later is required.')"

required_commands="curl shasum"
if [[ "${TUNLET_RUNTIME}" == microvm ]]; then
  required_commands="${required_commands} mksquashfs zstd"
  [[ -n "${TUNLET_BUNDLED_BIN:-}" ]] || required_commands="${required_commands} swiftc"
else
  required_commands="${required_commands} container"
fi
for command_name in ${required_commands}; do
  command -v "${command_name}" >/dev/null 2>&1 || {
    if [[ "${command_name}" == mksquashfs || "${command_name}" == zstd ]]; then
      fail "$(tunlet_text '缺少打包工具，请先运行：brew install squashfs zstd' 'Missing packaging tools. Run: brew install squashfs zstd')"
    fi
    if [[ "${command_name}" == "container" ]]; then
      fail "$(tunlet_text '缺少 Apple Container，请从 https://github.com/apple/container/releases/latest 安装。' 'Apple Container is missing. Install it from https://github.com/apple/container/releases/latest')"
    fi
    fail "$(tunlet_text "缺少命令：${command_name}" "Missing command: ${command_name}")"
  }
done

source "${ROOT_DIR}/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"
tunlet_ui_title "准备运行环境" "Prepare runtime"
tunlet_setup_event "stage:initializing"
tunlet_check_setup_cancel
if ! "${ROOT_DIR}/scripts/build-credentials.sh"; then
  tunlet_ui_warn "无法安装钥匙串集成，仍可手动输入密码。" \
    "Keychain integration could not be installed; manual password entry remains available."
  tunlet_ui_note "可运行 xcode-select --install 安装 Command Line Tools。" \
    "Install Command Line Tools with: xcode-select --install"
fi

download_official_package() {
  local output="$1"
  tunlet_ui_step "正在从深信服官方 CDN 下载 aTrust ${ATRUST_VERSION} ARM64…" \
    "Downloading aTrust ${ATRUST_VERSION} ARM64 from Sangfor's official CDN..."
  if ! tunlet_progress_download client official 198207056 "$output" curl --fail --location --retry 3 --connect-timeout 8 --speed-limit 1024 --speed-time 20 --max-time 900 --progress-bar \
    "${ATRUST_URL}" --output "${output}"; then
    if [[ "${http_proxy:-}${https_proxy:-}${HTTP_PROXY:-}${HTTPS_PROXY:-}" == *"127.0.0.1"* ]]; then
      tunlet_ui_warn "当前本地代理不可用，将临时直连重试。" \
        "The configured local proxy is unavailable. Retrying without it..."
      rm -f "${output}"
      tunlet_progress_download client official 198207056 "$output" env -u http_proxy -u https_proxy -u all_proxy \
        -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
        curl --fail --location --retry 3 --connect-timeout 8 --speed-limit 1024 --speed-time 20 --max-time 900 --progress-bar \
          "${ATRUST_URL}" --output "${output}"
    else
      return 1
    fi
  fi

  tunlet_check_setup_cancel
  local actual_sha256
  actual_sha256="$(shasum -a 256 "${output}" | awk '{print $1}')"
  [[ "${actual_sha256}" == "${ATRUST_SHA256}" ]] || {
    rm -f "${output}"
    fail "$(tunlet_text '安装包校验失败，下载文件已删除。' 'Package checksum mismatch. The downloaded file was removed.')"
  }
  tunlet_setup_event "verified:client"
  tunlet_ui_ok "安装包校验通过。" "Package checksum verified."
}

select_local_package() {
  local selected
  read -r -p "$(tunlet_ui_prompt '将 ARM64 .deb 或 .zip 文件拖到这里，然后按回车：' 'Drag an ARM64 .deb or .zip here, then press Enter: ')" selected
  selected="${selected#\'}"
  selected="${selected%\'}"
  selected="${selected#\"}"
  selected="${selected%\"}"
  selected="${selected//\\ / }"
  printf '%s\n' "${selected}"
}

prepare_package() {
  local source="$1"
  [[ -f "${source}" ]] || fail "$(tunlet_text "找不到安装包：${source}" "Package not found: ${source}")"

  case "${source}" in
    *.zip|*.ZIP)
      command -v unzip >/dev/null 2>&1 || fail "$(tunlet_text '处理 .zip 安装包需要 unzip。' 'unzip is required for .zip packages.')"
      [[ -n "${TEMP_DIR}" ]] || TEMP_DIR="$(mktemp -d "${TEMP_ROOT}/tunlet-setup.XXXXXX")"
      unzip -q "${source}" -d "${TEMP_DIR}/package"
      local extracted
      extracted="$(find "${TEMP_DIR}/package" -type f -name 'aTrustInstaller_arm64.deb' -print -quit)"
      [[ -n "${extracted}" ]] || fail "$(tunlet_text '压缩包中没有 aTrustInstaller_arm64.deb。' 'The archive does not contain aTrustInstaller_arm64.deb.')"
      PACKAGE_PATH="${extracted}"
      ;;
    *.deb|*.DEB)
      PACKAGE_PATH="${source}"
      ;;
    *)
      fail "$(tunlet_text '安装包必须是 ARM64 .deb，或包含它的 .zip。' 'The package must be an ARM64 .deb or a .zip containing it.')"
      ;;
  esac
}

[[ "$#" -le 1 ]] || fail "$(tunlet_text "用法：${SETUP_COMMAND} [ARM64 安装包路径]" "Usage: ${SETUP_COMMAND} [ARM64 package path]")"

if [[ "${TUNLET_RUNTIME}" == microvm && -s "${STATE_DIR}/microvm/rootfs.sqsh" && \
      -s "${STATE_DIR}/microvm/vmlinux" ]]; then
  read -r -p "$(tunlet_ui_prompt 'MicroVM 运行文件已存在，是否重新构建？[y/N] ' 'MicroVM runtime exists. Rebuild it? [y/N] ')" rebuild
  case "${rebuild:-n}" in
    y|Y|yes|YES) ;;
    *)
      bash "${ROOT_DIR}/scripts/build-vm-runner.sh"
      print_completion
      exit 0
      ;;
  esac
fi

if [[ "${VM_ARCH}" == amd64 && "$#" == 0 ]]; then
  fail "$(tunlet_text 'Intel Mac 请提供机构的 Linux AMD64 安装包路径。' 'On Intel Macs, supply your institution’s Linux AMD64 package path.')"
fi

if [[ "${TUNLET_RUNTIME}" != microvm ]] && ! container system status >/dev/null 2>&1; then
  container system start
  STARTED_SYSTEM=1
fi

if [[ "${TUNLET_RUNTIME}" != microvm ]] && container image list | awk \
  '$1 == "tunlet-runtime" && $2 == "local-arm64" { found = 1 } END { exit !found }'; then
  read -r -p "$(tunlet_ui_prompt 'Tunlet 镜像已存在，是否重新构建？[y/N] ' 'A Tunlet image already exists. Rebuild it? [y/N] ')" rebuild
  case "${rebuild:-n}" in
    y|Y|yes|YES) ;;
    *)
      tunlet_ui_ok "已保留现有镜像。" "Kept the existing image."
      print_completion
      exit 0
      ;;
  esac
fi

download_base_assets() {
  tunlet_setup_event "stage:selecting"
  source "${ROOT_DIR}/scripts/lib/download-base.sh"
  local manifest_digest
  case "$VM_ARCH" in
    arm64) manifest_digest="$MICROVM_MANIFEST_ARM64" ;;
    amd64) manifest_digest="$MICROVM_MANIFEST_AMD64" ;;
  esac
  tunlet_download_verified_base "$VM_ARCH" "$MICROVM_ASSETS" "$manifest_digest" "$MICROVM_BASE_URL" "$MICROVM_GITEE_URL"
}
prepare_base_directory() {
  [[ -n "$TEMP_DIR" ]] || TEMP_DIR="$(mktemp -d "${TEMP_ROOT}/tunlet-setup.XXXXXX")"
  MICROVM_ASSETS="$TEMP_DIR/assets"
  mkdir -p "$MICROVM_ASSETS"
}
start_gui_base_download() {
  [[ "${TUNLET_GUI_EVENTS:-0}" == 1 && -n "${TUNLET_SETUP_CANCEL_FILE:-}" &&
     "$TUNLET_RUNTIME" == microvm && -z "$MICROVM_ASSETS" ]] || return 0
  prepare_base_directory
  download_base_assets &
  BASE_DOWNLOAD_PID=$!
}
emit_download_plan() {
  local client="$1" kernel=0 base=0
  if [[ "$TUNLET_RUNTIME" == microvm && -z "$MICROVM_ASSETS" ]]; then
    case "$VM_ARCH" in
      arm64) kernel=24939008; base=37391577 ;;
      amd64) kernel=10954240; base=38020838 ;;
    esac
  fi
  tunlet_setup_event "plan:$client:$kernel:$base"
}
official_download=0
package_source="${1:-}"
if [[ -z "${package_source}" ]]; then
  printf '%s\n' "$(tunlet_text '选择安装包来源：' 'Select a package source:')"
  printf '%s\n' "$(tunlet_text "  1. 从深信服官方 CDN 下载已验证版本 ${ATRUST_VERSION}" "  1. Download verified version ${ATRUST_VERSION} from Sangfor's official CDN")"
  printf '%s\n' "$(tunlet_text '  2. 使用本地安装包' '  2. Use a local package')"
  read -r -p "$(tunlet_ui_prompt '选择 [1]：' 'Choice [1]: ')" choice
  choice="${choice:-1}"
  case "${choice}" in
    1)
      TEMP_DIR="$(mktemp -d "${TEMP_ROOT}/tunlet-setup.XXXXXX")"
      package_source="${TEMP_DIR}/aTrustInstaller_arm64.deb"
      official_download=1
      emit_download_plan 198207056
      start_gui_base_download
      download_official_package "${package_source}"
      ;;
    2)
      package_source="$(select_local_package)"
      ;;
    *)
      fail "$(tunlet_text '选项无效。' 'Invalid choice.')"
      ;;
  esac
fi

if [[ "$official_download" == 0 ]]; then
  emit_download_plan 0
  start_gui_base_download
fi
tunlet_check_setup_cancel
prepare_package "${package_source}"
tunlet_check_setup_cancel

if [[ "${TUNLET_RUNTIME}" == microvm ]]; then
  if [[ -n "$BASE_DOWNLOAD_PID" ]]; then
    wait "$BASE_DOWNLOAD_PID"
    BASE_DOWNLOAD_PID=""
  elif [[ -z "$MICROVM_ASSETS" ]]; then
    prepare_base_directory
    download_base_assets
  fi
  tunlet_check_setup_cancel
  tunlet_setup_event "stage:assembling"
  bash "${ROOT_DIR}/scripts/setup-microvm.sh" "${MICROVM_ASSETS}" "${PACKAGE_PATH}"
  print_completion
  exit 0
fi

if container image list | awk \
  '$1 == "rust" && $2 == "1-bookworm" { found = 1 } END { exit !found }'; then
  BUILD_BASE_IMAGE_PRESENT=1
fi

BUILD_STARTED=1
"${ROOT_DIR}/scripts/build-image.sh" "${PACKAGE_PATH}"
"${ROOT_DIR}/scripts/test-runtime.sh"

print_completion
