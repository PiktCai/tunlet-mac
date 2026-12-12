#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ASSEMBLER="${1:-${ROOT_DIR}/scripts/assemble-rootfs.sh}"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/tunlet-rootfs-test.XXXXXX")"
trap 'rm -rf -- "${test_dir}"' EXIT

# Base assembly must never clear an existing directory.
if [[ "$(uname -s)" == Linux ]]; then
  mkdir "$test_dir/existing"
  printf keep > "$test_dir/existing/marker"
  if bash "$ROOT_DIR/scripts/init-runtime.sh" --output-root "$test_dir/existing" 2>/dev/null; then
    echo 'Base assembly accepted an existing output directory' >&2
    exit 1
  fi
  [[ "$(<"$test_dir/existing/marker")" == keep ]]
fi

# Synthetic package contents; no vendor files and no network dependencies.
mkdir -p "${test_dir}/base" "${test_dir}/data/usr/share/sangfor/aTrust/resources/bin" \
  "${test_dir}/tools" "${test_dir}/out"
fixture_bin="${test_dir}/data/usr/share/sangfor/aTrust/resources/bin"
mkdir -p "${fixture_bin}/plugins/aTrustCore"
for file in aTrustAgent aTrustXtunnel-64 libaTrustSDK.so plugins/aTrustCore/libaTrustCore.so; do
  printf fixture > "${fixture_bin}/${file}"
done
chmod +x "${fixture_bin}/aTrustAgent" "${fixture_bin}/aTrustXtunnel-64"
mkdir -p "${test_dir}/control"
case "$(uname -m)" in
  arm64|aarch64) fixture_arch=arm64 ;;
  *) fixture_arch=amd64 ;;
esac
printf 'Package: tunlet-test\nVersion: 0\nArchitecture: %s\n' "$fixture_arch" > "${test_dir}/control/control"
printf '2.0\n' > "${test_dir}/debian-binary"
tar -czf "${test_dir}/control.tar.gz" -C "${test_dir}/control" .
tar -czf "${test_dir}/base.tar.gz" -C "${test_dir}/base" .
make_package() {
  tar -czf "${test_dir}/data.tar.gz" -C "${test_dir}/data" .
  # GNU/SVR4 member names end in '/', as in the official Debian package.
  local archive_size member
  {
    printf '!<arch>\n'
    for member in debian-binary control.tar.gz data.tar.gz; do
      archive_size="$(wc -c < "${test_dir}/${member}" | tr -d ' ')"
      printf '%-16s%-12s%-6s%-6s%-8s%-10s`\n' "${member}/" 0 0 0 100644 "$archive_size"
      cat "${test_dir}/${member}"
      if (( archive_size % 2 )); then printf '\n'; fi
    done
  } > "${test_dir}/package.deb"
}
make_package

# Stub only image construction to exercise transactional output handling.
printf '%s\n' '#!/bin/sh' \
  'if [ "$1" = -help ]; then echo zstd; exit 0; fi' \
  'printf ran > "$PACK_MARKER"' \
  'printf new-image > "$2"' \
  '[ "${FAIL_PACK:-0}" = 0 ]' > "${test_dir}/tools/mksquashfs"
chmod +x "${test_dir}/tools/mksquashfs"
export PATH="${test_dir}/tools:${PATH}"
export PACK_MARKER="${test_dir}/packed"

output="${test_dir}/out/rootfs.sqsh"
printf old-image > "${output}"
assemble() {
  bash "${ASSEMBLER}" --base "${test_dir}/base.tar.gz" \
    --atrust-deb "${test_dir}/package.deb" --output "${output}" --accept-upstream-license
}

if FAIL_PACK=1 assemble; then
  echo 'Expected packing failure' >&2
  exit 1
fi
[[ "$(<"${PACK_MARKER}")" == ran ]]
[[ "$(<"${output}")" == old-image ]]
[[ -z "$(find "${test_dir}/out" -name '.tunlet-rootfs.*' -print)" ]]
assemble
[[ "$(<"${output}")" == new-image ]]
[[ -z "$(find "${test_dir}/out" -name '.tunlet-rootfs.*' -print)" ]]

# A malicious package must not redirect a host-side cleanup through a symlink.
mkdir -p "${test_dir}/host"
printf keep > "${test_dir}/host/libstdc++.so.6"
ln -s "${test_dir}/host" "${test_dir}/data/usr/share/sangfor/aTrust/resources/lib"
make_package
if assemble; then
  echo 'Accepted a package directory pointing outside the staging tree' >&2
  exit 1
fi
[[ "$(<"${test_dir}/host/libstdc++.so.6")" == keep ]]

rm "${test_dir}/data/usr/share/sangfor/aTrust/resources/lib" "${fixture_bin}/libaTrustSDK.so" "$PACK_MARKER"
make_package
if assemble; then
  echo 'Accepted a package without the SDK' >&2
  exit 1
fi
[[ ! -e "$PACK_MARKER" ]]
echo 'Tunlet rootfs output transaction test passed.'
