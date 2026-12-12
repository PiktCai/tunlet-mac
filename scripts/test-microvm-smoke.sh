#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
[[ $# == 3 || $# == 4 ]] || { echo 'Usage: test-microvm-smoke.sh <assets-dir> <Linux-test-guest> <signed-macOS-runner> [Linux-test-bridge]' >&2; exit 2; }
assets="$(cd "$1" && pwd)"
guest="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
runner="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"
case "$(uname -m)" in
  arm64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
  *) exit 1 ;;
esac
for file in "vmlinux-${arch}" "tunlet-base-${arch}.tar.zst"; do
  expected="$(awk -v name="$file" '$2 == name {print $1}' "$assets/SHA256SUMS-${arch}.txt")"
  actual="$(shasum -a 256 "$assets/$file" | awk '{print $1}')"
  [[ "$expected" == "$actual" ]] || { echo "Checksum mismatch: $file" >&2; exit 1; }
done
codesign --verify --strict "$runner"
command -v python3 >/dev/null
test_root="$(mktemp -d "${TMPDIR:-/tmp}/tunlet-microvm-smoke.XXXXXX")"
state="$test_root/state with spaces"
cleanup() {
  if ! TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" stop >/dev/null 2>&1; then
    echo "VM cleanup failed; retained test state: $state" >&2
    return 1
  fi
  rm -rf -- "$test_root"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$test_root/root" "$state/bin" "$state/microvm"
zstd -dc "$assets/tunlet-base-${arch}.tar.zst" | tar -xf - -C "$test_root/root"
mkdir -p "$test_root/root/usr/share/sangfor/aTrust/resources/bin"
install -m 0755 "$guest" "$test_root/root/opt/tunlet/tunlet-supervisor"
if [[ $# == 4 ]]; then
  install -m 0755 "$4" "$test_root/root/opt/tunlet/vsock-bridge"
fi
cp "$runner" "$state/bin/tunlet-vm"
cp "$assets/vmlinux-${arch}" "$state/microvm/vmlinux"
mksquashfs "$test_root/root" "$state/microvm/rootfs.sqsh" \
  -comp zstd -all-root -no-xattrs -noappend -no-progress > "$test_root/pack.log"

# Exercise the real UI and launchd lifecycle using synthetic credentials only.
if printf 'vpn.example.test\nsmoke-user\ntest-only-password\n000000\n' | \
    TUNLET_LANG=en TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" start > "$test_root/failed-login.log" 2>&1; then
  echo 'Invalid fixture SMS code was accepted' >&2
  exit 1
fi
grep -q 'SMS verification code sent' "$test_root/failed-login.log"
grep -q 'Login failed' "$test_root/failed-login.log"
TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" stop
printf 'vpn.example.test\nsmoke-user\ntest-only-password\n123456\n' | \
  TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" start
status="$(TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" --lang en status)"
[[ "$status" == *'aTrust tunnel: connected'* ]]
python3 "$ROOT_DIR/scripts/fixtures/vsock-concurrency.py"
http="$(curl -q --noproxy '*' --silent --max-time 5 --output /dev/null --write-out '%{http_code}' http://127.0.0.1:54680/status)"
[[ "$http" == 401 ]]
http="$(curl -q --noproxy '' --fail --silent --show-error --head --max-time 20 \
  --proxy socks5h://127.0.0.1:11080 https://www.kernel.org/ --output /dev/null --write-out '%{http_code}')"
[[ "$http" == 200 ]]
TUNLET_STATE_DIR="$state" "$ROOT_DIR/tunlet" stop
[[ ! -e "$state/vm.pid" && ! -e "$state/helper-token" ]]
if launchctl list "io.github.piktcai.tunlet.vm.$(printf '%s' "$state" | shasum -a 256 | cut -c 1-16)" >/dev/null 2>&1; then
  echo 'Stopped VM left a launchd job' >&2
  exit 1
fi
echo 'MicroVM smoke passed: simulated MFA, real SOCKS/DNS/TLS, 64 idle tunnels, launchd persistence, stop, paths with spaces.'
