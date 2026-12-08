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

for cmd in tar mksquashfs; do
  command -v "${cmd}" >/dev/null 2>&1 || fail "missing required command: ${cmd} (on macOS: brew install squashfs)"
done

if [[ "$(uname -s)" != Darwin ]]; then
  command -v ar >/dev/null 2>&1 || fail "missing ar"
fi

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
OUTPUT_STAGE=""
cleanup() {
  [[ -z "${OUTPUT_STAGE}" ]] || rm -rf -- "${OUTPUT_STAGE}"
  rm -rf -- "${WORK_DIR}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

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

# These parent directories are subsequently modified on the host. A package
# symlink must never redirect those writes outside the private staging tree.
validate_runtime_parents() {
  local root="$1" relative
  for relative in usr usr/share usr/share/sangfor usr/share/sangfor/aTrust \
      usr/share/sangfor/aTrust/resources usr/share/sangfor/aTrust/resources/bin \
      usr/share/sangfor/aTrust/resources/lib; do
    [[ ! -L "${root}/${relative}" ]] || fail "symlinked runtime directory: ${relative}"
  done
}
validate_runtime_parents "${STAGE_DIR}"

# 2. Extract upstream aTrust .deb using macOS system bsdtar or portable ar on Linux.
deb_members() {
  if [[ "$(uname -s)" == Darwin ]]; then /usr/bin/tar -tf "$1"; else ar t "$1"; fi
}
deb_abs="$(cd "$(dirname "${ATRUST_DEB}")" && pwd)/$(basename "${ATRUST_DEB}")"
data_member="$(deb_members "${deb_abs}" | awk '/^data\.tar\.(xz|gz|zst)\/?$/ { print; exit }')"
[[ -n "${data_member}" ]] || fail "could not find data.tar.* inside ${ATRUST_DEB}"
data_tar="${DEB_AR_DIR}/${data_member%/}"
if [[ "$(uname -s)" == Darwin ]]; then
  # Apple ar lists GNU/SVR4 member names but cannot reliably extract them.
  /usr/bin/tar -xOf "${deb_abs}" "${data_member%/}" >"${data_tar}"
else
  ar p "${deb_abs}" "${data_member}" >"${data_tar}"
fi

control_member="$(deb_members "${deb_abs}" | awk '/^control\.tar\.(xz|gz|zst)\/?$/ { print; exit }')"
[[ -n "${control_member}" ]] || fail "upstream .deb is missing control metadata"
if [[ -n "${control_member}" ]]; then
  control_tar="${DEB_AR_DIR}/${control_member%/}"
  if [[ "$(uname -s)" == Darwin ]]; then
    /usr/bin/tar -xOf "${deb_abs}" "${control_member%/}" >"${control_tar}"
  else
    ar p "${deb_abs}" "${control_member}" >"${control_tar}"
  fi
  if [[ "${control_tar}" == *.zst ]]; then
    control="$(zstd -dc "${control_tar}" | tar -xOf - ./control)"
  else
    control="$(tar -xOf "${control_tar}" ./control)"
  fi
  package_arch="$(printf '%s\n' "$control" | awk '$1 == "Architecture:" { print $2 }')"
  case "$(uname -m)" in
    arm64|aarch64) expected_arch=arm64 ;;
    x86_64|amd64) expected_arch=amd64 ;;
    *) fail "unsupported host architecture" ;;
  esac
  [[ "$package_arch" == "$expected_arch" ]] || \
    fail "package architecture ${package_arch} does not match ${expected_arch}"
fi

case "${data_tar}" in
  *.tar.xz) tar -xJf "${data_tar}" -C "${DEB_EXT_DIR}" ;;
  *.tar.gz) tar -xzf "${data_tar}" -C "${DEB_EXT_DIR}" ;;
  *.tar.zst)
    command -v zstd >/dev/null 2>&1 || fail "zstd is required to extract ${data_tar}"
    zstd -dc "${data_tar}" | tar -xf - -C "${DEB_EXT_DIR}"
    ;;
  *) fail "unsupported data archive in deb: ${data_tar}" ;;
esac

validate_runtime_parents "${DEB_EXT_DIR}"
ATRUST_RES="${DEB_EXT_DIR}/usr/share/sangfor/aTrust/resources"
[[ -d "${ATRUST_RES}/bin" ]] || fail "upstream .deb missing /usr/share/sangfor/aTrust/resources/bin"
for executable in aTrustAgent aTrustXtunnel-64; do
  [[ -s "${ATRUST_RES}/bin/${executable}" && -x "${ATRUST_RES}/bin/${executable}" && \
     ! -L "${ATRUST_RES}/bin/${executable}" ]] || fail "missing runtime executable: ${executable}"
done
for library in libaTrustSDK.so plugins/aTrustCore/libaTrustCore.so; do
  [[ -s "${ATRUST_RES}/bin/${library}" && ! -L "${ATRUST_RES}/bin/${library}" ]] || \
    fail "missing runtime library: ${library}"
done

mkdir -p "${STAGE_DIR}/usr/share/sangfor/aTrust/resources"
cp -a "${ATRUST_RES}/bin" "${STAGE_DIR}/usr/share/sangfor/aTrust/resources/"
if [[ -d "${ATRUST_RES}/lib" ]]; then
  cp -a "${ATRUST_RES}/lib" "${STAGE_DIR}/usr/share/sangfor/aTrust/resources/"
fi
# Use the base distro's libstdc++ consistently with its Qt libraries.
rm -f -- "${STAGE_DIR}/usr/share/sangfor/aTrust/resources/lib/libstdc++.so.6"

# Ensure runtime mountpoints exist inside the read-only SquashFS image
mkdir -p \
  "${STAGE_DIR}/proc" \
  "${STAGE_DIR}/sys" \
  "${STAGE_DIR}/dev" \
  "${STAGE_DIR}/run" \
  "${STAGE_DIR}/tmp" \
  "${STAGE_DIR}/root" \
  "${STAGE_DIR}/home" \
  "${STAGE_DIR}/var/log" \
  "${STAGE_DIR}/var/tmp" \
  "${STAGE_DIR}/usr/share/sangfor/.aTrust"

# 3. Pack read-only SquashFS image
mkdir -p "$(dirname "${OUTPUT_SQSH}")"
OUTPUT_STAGE="$(mktemp -d "$(dirname "${OUTPUT_SQSH}")/.tunlet-rootfs.XXXXXX")"
staged_image="${OUTPUT_STAGE}/rootfs.sqsh"
mksquashfs "${STAGE_DIR}" "${staged_image}" -comp zstd -all-root -no-xattrs -noappend -no-progress >/dev/null
[[ -s "${staged_image}" ]] || fail "image assembly produced an empty file"
mv -f -- "${staged_image}" "${OUTPUT_SQSH}"

echo "assembled ${OUTPUT_SQSH} ($(du -h "${OUTPUT_SQSH}" | awk '{print $1}'))"
