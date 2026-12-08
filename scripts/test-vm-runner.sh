#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
temp_root="${TMPDIR:-/tmp}"
temp_root="${temp_root%/}"
test_state="$(mktemp -d "${temp_root}/tunlet-vm-test.XXXXXX")"
trap 'rm -rf -- "${test_state}"' EXIT

TUNLET_STATE_DIR="${test_state}" bash "${ROOT_DIR}/scripts/build-vm-runner.sh"
runner="${test_state}/bin/tunlet-vm"
codesign --verify --strict "${runner}"

assert_rejected() {
  local expected="$1" output
  shift
  if output="$("${runner}" "$@" 2>&1)"; then
    echo "Expected command to fail: $*" >&2
    exit 1
  fi
  [[ "${output}" == *"${expected}"* ]] || {
    echo "Unexpected error: ${output}" >&2
    exit 1
  }
}

"${runner}" --help | grep -q 'Usage:'
"${runner}" run --help | grep -q 'Usage:'
assert_rejected 'Invalid --memory-mb' run --memory-mb 18446744073709551615
assert_rejected 'Kernel not found' run --kernel "${test_state}/missing" --rootfs "${test_state}/missing"

# Placeholder files only reach argument validation, never VM creation.
touch "${test_state}/kernel" "${test_state}/rootfs"
assert_rejected 'Duplicate host ports' run --kernel "${test_state}/kernel" --rootfs "${test_state}/rootfs" \
  --forward 127.0.0.1:18080:18080 --forward 127.0.0.1:18080:18081

if output="$(perl -MFcntl=:flock -e '
  open my $lock, "+>", shift @ARGV or die $!;
  flock($lock, LOCK_EX) or die $!;
  system @ARGV;
  exit($? >> 8);
' "${test_state}/session.pid" "${runner}" run --kernel "${test_state}/kernel" \
  --rootfs "${test_state}/rootfs" --pid-file "${test_state}/session.pid" 2>&1)"; then
  echo 'Runner accepted a locked session' >&2
  exit 1
fi
[[ "${output}" == *'session is already running'* ]]

TUNLET_STATE_DIR="${test_state}" bash "${ROOT_DIR}/scripts/build-vm-runner.sh"
echo 'Tunlet VM runner regression test passed.'
