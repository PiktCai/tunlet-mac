#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  assemble-rootfs.sh --base <tunlet-base.tar.*> --atrust-deb <aTrustInstaller.deb> --output <rootfs.sqsh> --accept-upstream-license [--sha256 <hex>]

Assembles a read-only SquashFS microVM rootfs locally on macOS or Linux without
requiring Docker or Apple Container. Only extracts Sangfor aTrust locally; never
redistributes upstream binaries.
USAGE
}

fail() {
  echo "assemble-rootfs: $*" >&2
  exit 1
}

to_lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

BASE_ARCHIVE=""
ATRUST_DEB=""
OUTPUT_SQSH=""
ACCEPT_LICENSE=0
SHA256=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)
      [[ $# -ge 2 ]] || fail "--base requires a path"
      BASE_ARCHIVE="$2"
      shift 2
      ;;
    --atrust-deb)
      [[ $# -ge 2 ]] || fail "--atrust-deb requires a path"
      ATRUST_DEB="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || fail "--output requires a path"
      OUTPUT_SQSH="$2"
      shift 2
      ;;
    --sha256)
      [[ $# -ge 2 ]] || fail "--sha256 requires a hex digest"
      SHA256="$2"
      shift 2
      ;;
    --accept-upstream-license)
      ACCEPT_LICENSE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument: $1"
      ;;
  esac
done

[[ "${ACCEPT_LICENSE}" == "1" ]] || fail "pass --accept-upstream-license after confirming your aTrust license permits local extraction"
[[ -f "${BASE_ARCHIVE}" ]] || fail "base runtime archive not found: ${BASE_ARCHIVE}"
[[ -f "${ATRUST_DEB}" ]] || fail "aTrust .deb not found: ${ATRUST_DEB}"
[[ -n "${OUTPUT_SQSH}" ]] || fail "--output is required"

for cmd in ar tar mksquashfs; do
  command -v "${cmd}" >/dev/null 2>&1 || fail "missing required command: ${cmd} (on macOS: brew install squashfs)"
done

if [[ -n "${SHA256}" ]]; then
  if command -v shasum >/dev/null 2>&1; then
    actual_sha="$(shasum -a 256 "${ATRUST_DEB}" | awk '{print $1}')"
  else
    actual_sha="$(sha256sum "${ATRUST_DEB}" | awk '{print $1}')"
  fi
  if [[ "$(to_lower "${actual_sha}")" != "$(to_lower "${SHA256}")" ]]; then
    fail "sha256 mismatch: expected ${SHA256}, got ${actual_sha}"
  fi
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tunlet-rootfs.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT INT TERM

STAGE_DIR="${WORK_DIR}/rootfs"
DEB_AR_DIR="${WORK_DIR}/deb-ar"
DEB_EXT_DIR="${WORK_DIR}/deb-extract"
mkdir -p "${STAGE_DIR}" "${DEB_AR_DIR}" "${DEB_EXT_DIR}"

# 1. Extract open-source base runtime
case "${BASE_ARCHIVE}" in
  *.tar.zst|*.tzst)
    command -v zstd >/dev/null 2>&1 || fail "zstd is required to extract ${BASE_ARCHIVE}"
    zstd -dc "${BASE_ARCHIVE}" | tar -xf - -C "${STAGE_DIR}"
    ;;
  *.tar.gz|*.tgz)
    tar -xzf "${BASE_ARCHIVE}" -C "${STAGE_DIR}"
    ;;
  *.tar.xz)
    tar -xJf "${BASE_ARCHIVE}" -C "${STAGE_DIR}"
    ;;
  *)
    tar -xf "${BASE_ARCHIVE}" -C "${STAGE_DIR}"
    ;;
esac

# 2. Extract upstream aTrust .deb using portable ar + tar (works natively on macOS)
deb_abs="$(cd "$(dirname "${ATRUST_DEB}")" && pwd)/$(basename "${ATRUST_DEB}")"
(cd "${DEB_AR_DIR}" && ar x "${deb_abs}")
data_tar="$(find "${DEB_AR_DIR}" -maxdepth 1 -type f -name 'data.tar.*' | sort | head -n 1)"
[[ -n "${data_tar}" ]] || fail "could not find data.tar.* inside ${ATRUST_DEB}"

case "${data_tar}" in
  *.tar.xz) tar -xJf "${data_tar}" -C "${DEB_EXT_DIR}" ;;
  *.tar.gz) tar -xzf "${data_tar}" -C "${DEB_EXT_DIR}" ;;
  *.tar.zst)
    command -v zstd >/dev/null 2>&1 || fail "zstd is required to extract ${data_tar}"
    zstd -dc "${data_tar}" | tar -xf - -C "${DEB_EXT_DIR}"
    ;;
  *) fail "unsupported data archive in deb: ${data_tar}" ;;
esac

ATRUST_RES="${DEB_EXT_DIR}/usr/share/sangfor/aTrust/resources"
[[ -d "${ATRUST_RES}/bin" ]] || fail "upstream .deb missing /usr/share/sangfor/aTrust/resources/bin"

mkdir -p "${STAGE_DIR}/usr/share/sangfor/aTrust/resources"
cp -a "${ATRUST_RES}/bin" "${STAGE_DIR}/usr/share/sangfor/aTrust/resources/"
if [[ -d "${ATRUST_RES}/lib" ]]; then
  cp -a "${ATRUST_RES}/lib" "${STAGE_DIR}/usr/share/sangfor/aTrust/resources/"
fi

# Ensure runtime mountpoints exist inside the read-only SquashFS image
mkdir -p \
  "${STAGE_DIR}/proc" \
  "${STAGE_DIR}/sys" \
  "${STAGE_DIR}/dev" \
  "${STAGE_DIR}/run" \
  "${STAGE_DIR}/tmp" \
  "${STAGE_DIR}/root" \
  "${STAGE_DIR}/var/log" \
  "${STAGE_DIR}/var/tmp" \
  "${STAGE_DIR}/usr/share/sangfor/.aTrust"

# 3. Pack read-only SquashFS image
mkdir -p "$(dirname "${OUTPUT_SQSH}")"
rm -f "${OUTPUT_SQSH}"
if mksquashfs -help 2>&1 | grep -q zstd; then
  mksquashfs "${STAGE_DIR}" "${OUTPUT_SQSH}" -comp zstd -noappend -no-progress >/dev/null
else
  mksquashfs "${STAGE_DIR}" "${OUTPUT_SQSH}" -comp gzip -noappend -no-progress >/dev/null
fi

echo "assembled ${OUTPUT_SQSH} ($(du -h "${OUTPUT_SQSH}" | awk '{print $1}'))"
