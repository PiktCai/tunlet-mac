#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "${ROOT_DIR}/scripts/lib/ui.sh"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
OUTPUT_DIR="${STATE_DIR}/bin"
OUTPUT_PATH="${OUTPUT_DIR}/tunlet-vm"
HASH_PATH="${OUTPUT_DIR}/tunlet-vm.sha256"
SOURCE_PATH="${ROOT_DIR}/Sources/TunletVM/main.swift"
ENTITLEMENTS_PATH="${ROOT_DIR}/Sources/TunletVM/TunletVM.entitlements"
TEMP_ROOT="${TMPDIR:-/tmp}"
TEMP_ROOT="${TEMP_ROOT%/}"

fail() {
  tunlet_ui_error "微虚机启动器：$*" "MicroVM runner: $*"
  exit 1
}

command -v shasum >/dev/null 2>&1 || fail "$(tunlet_text '缺少 shasum。' 'shasum is required.')"

source_hash="$(
  shasum -a 256 "${SOURCE_PATH}" "${ENTITLEMENTS_PATH}" "$0" \
    | shasum -a 256 \
    | awk '{print $1}'
)"
if [[ -x "${OUTPUT_PATH}" && -f "${HASH_PATH}" ]] &&
   [[ "$(<"${HASH_PATH}")" == "${source_hash}" ]]; then
  tunlet_ui_ok "微虚机启动器已是最新版本。" "MicroVM runner is up to date."
  exit 0
fi

# Installed GUI bundles contain the signed helper built from this source.
if [[ -n "${TUNLET_BUNDLED_BIN:-}" ]]; then
  bundled="${TUNLET_BUNDLED_BIN}/tunlet-vm"
  [[ -x "$bundled" ]] || fail "Bundled helper is missing."
  codesign --verify --strict "$bundled" || fail "Bundled helper signature is invalid."
  mkdir -p "${OUTPUT_DIR}"
  install -m 0755 "$bundled" "${OUTPUT_PATH}"
  printf '%s\n' "${source_hash}" >"${HASH_PATH}"
  chmod 600 "${HASH_PATH}"
  tunlet_ui_ok "已安装应用内置组件。" "Bundled helper installed."
  exit 0
fi

command -v swiftc >/dev/null 2>&1 || \
  fail "$(tunlet_text '需要 Swift。请运行 xcode-select --install 安装 Command Line Tools。' 'Swift is required. Install Xcode Command Line Tools with: xcode-select --install')"
command -v codesign >/dev/null 2>&1 || fail "$(tunlet_text '缺少 codesign。' 'codesign is required.')"

scratch_dir="$(mktemp -d "${TEMP_ROOT}/tunlet-vm-swift.XXXXXX")"
cleanup() {
  if [[ "${scratch_dir}" == "${TEMP_ROOT}/tunlet-vm-swift."* ]]; then
    rm -rf -- "${scratch_dir}"
  fi
}
trap cleanup EXIT INT TERM

swiftc \
  -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "${scratch_dir}/module-cache" \
  -O \
  -framework Virtualization \
  -framework Foundation \
  "${SOURCE_PATH}" \
  -o "${scratch_dir}/tunlet-vm"

codesign --force --sign - \
  --entitlements "${ENTITLEMENTS_PATH}" \
  --identifier io.github.piktcai.tunlet.vm \
  "${scratch_dir}/tunlet-vm"
codesign --verify --strict "${scratch_dir}/tunlet-vm"
mkdir -p "${OUTPUT_DIR}"
install -m 0755 "${scratch_dir}/tunlet-vm" "${OUTPUT_PATH}"
printf '%s\n' "${source_hash}" >"${HASH_PATH}"
chmod 600 "${HASH_PATH}"

tunlet_ui_ok "微虚机启动器已构建。" "MicroVM runner built."
