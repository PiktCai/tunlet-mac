#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="${TUNLET_STATE_DIR:-${ROOT_DIR}/.local}"
source "${ROOT_DIR}/scripts/lib/ui.sh"
source "${ROOT_DIR}/scripts/lib/microvm.sh"

[[ $# == 2 ]] || {
  echo 'Usage: setup-microvm.sh <verified-assets-directory> <aTrust.deb>' >&2
  exit 2
}
source "${ROOT_DIR}/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"
assets="$(cd "$1" && pwd)"
package="$2"
[[ -f "$package" ]] || { echo 'aTrust package not found' >&2; exit 1; }
tunlet_vm_running && {
  tunlet_ui_error "请先停止正在运行的 Tunlet。" "Stop Tunlet before updating the runtime."
  exit 1
}
previous="${STATE_DIR}/.microvm.previous"
if [[ ! -e "${VM_RUNTIME_DIR}" && -d "$previous" ]]; then
  mv "$previous" "${VM_RUNTIME_DIR}"
fi
case "$(uname -m)" in
  arm64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
  *) echo 'Unsupported host architecture' >&2; exit 1 ;;
esac
for file in "vmlinux-${arch}" "tunlet-base-${arch}.tar.zst"; do
  [[ -s "${assets}/${file}" ]] || { echo "Missing asset: ${file}" >&2; exit 1; }
done
# Verify the exact two inputs; do not accept paths supplied by a checksum file.
for file in "vmlinux-${arch}" "tunlet-base-${arch}.tar.zst"; do
  expected="$(awk -v name="$file" '$2 == name { print $1 }' "${assets}/SHA256SUMS-${arch}.txt")"
  actual="$(shasum -a 256 "${assets}/${file}" | awk '{print $1}')"
  [[ "$expected" == "$actual" ]] || { echo "Checksum mismatch: ${file}" >&2; exit 1; }
done

mkdir -p "${STATE_DIR}"
chmod 700 "${STATE_DIR}"
stage="$(mktemp -d "${STATE_DIR}/.microvm.XXXXXX")"
cleanup() {
  if [[ ! -e "${VM_RUNTIME_DIR}" && -d "$previous" ]]; then
    mv "$previous" "${VM_RUNTIME_DIR}"
  fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
bash "${ROOT_DIR}/scripts/build-vm-runner.sh"
bash "${ROOT_DIR}/scripts/assemble-rootfs.sh" \
  --base "${assets}/tunlet-base-${arch}.tar.zst" \
  --atrust-deb "$package" --output "${stage}/rootfs.sqsh" --accept-upstream-license
cp "${assets}/vmlinux-${arch}" "${stage}/vmlinux"
# Keep the old runtime until a complete replacement exists.
if [[ -e "$previous" ]]; then
  [[ -d "${VM_RUNTIME_DIR}" && -d "$previous" ]] || {
    echo 'Unexpected runtime recovery path; inspect .microvm.previous before retrying' >&2
    exit 1
  }
  # A previous run completed activation but was interrupted before old-data cleanup.
  rm -rf -- "$previous"
fi
if [[ -d "${VM_RUNTIME_DIR}" ]]; then
  mv "${VM_RUNTIME_DIR}" "$previous"
fi
if ! mv "$stage" "${VM_RUNTIME_DIR}"; then
  [[ ! -d "$previous" ]] || mv "$previous" "${VM_RUNTIME_DIR}"
  exit 1
fi
rm -rf -- "$previous"
printf 'microvm\n' > "${STATE_DIR}/runtime-backend"
chmod 600 "${STATE_DIR}/runtime-backend"
tunlet_ui_ok "MicroVM 运行环境已准备完成。" "MicroVM runtime is ready."
