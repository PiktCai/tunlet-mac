#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work"/{github,gitee,bin}
printf 'kernel fixture\n' > "$work/github/vmlinux-arm64"
printf 'base fixture\n' > "$work/github/tunlet-base-arm64.tar.zst"
(cd "$work/github" && shasum -a 256 vmlinux-arm64 tunlet-base-arm64.tar.zst > SHA256SUMS-arm64.txt)
cp "$work/github/"* "$work/gitee/"
pinned="$(shasum -a 256 "$work/github/SHA256SUMS-arm64.txt" | awk '{print $1}')"
cat > "$work/bin/curl" <<'MOCK'
#!/bin/bash
set -eu
output="" url="" probe=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) output="$2"; shift 2;;
    --write-out) probe=1; shift 2;;
    https://*) url="$1"; shift;;
    *) shift;;
  esac
done
source="${url#https://}"; source="${source%%/*}"
file="${url##*/}"
printf '%s %s\n' "$source" "$file" >> "$FIXTURE_ROOT/requests"
[[ -f "$FIXTURE_ROOT/$source/$file" ]] || exit 22
if [[ "${VERIFY_PARALLEL:-0}" == 1 && "$probe" == 0 ]]; then
  touch "$FIXTURE_ROOT/$file.started"
  for attempt in {1..50}; do
    [[ -f "$FIXTURE_ROOT/vmlinux-arm64.started" && -f "$FIXTURE_ROOT/tunlet-base-arm64.tar.zst.started" ]] && break
    sleep 0.1
  done
  [[ -f "$FIXTURE_ROOT/vmlinux-arm64.started" && -f "$FIXTURE_ROOT/tunlet-base-arm64.tar.zst.started" ]] || exit 99
fi
if [[ "${VERIFY_CANCEL:-0}" == 1 && "$probe" == 0 ]]; then
  touch "$FIXTURE_ROOT/$file.cancel-started"
  exec sleep 60
fi
cp "$FIXTURE_ROOT/$source/$file" "$output"
if [[ "$probe" == 1 ]]; then
  case "$source" in gitee) printf '0.01';; github) printf '0.50';; esac
fi
MOCK
chmod +x "$work/bin/curl"
export PATH="$work/bin:$PATH" FIXTURE_ROOT="$work"
source "$ROOT/scripts/lib/download-base.sh"
tunlet_ui_step() { :; }
run_download() { tunlet_download_verified_base arm64 "$1" "$pinned" https://github https://gitee; }
run_download "$work/out"
grep -q '^gitee vmlinux-arm64$' "$work/requests"
cmp "$work/out/vmlinux-arm64" "$work/github/vmlinux-arm64"
# Corrupted file at the faster source must fall back to the other source.
printf bad > "$work/gitee/vmlinux-arm64"
: > "$work/requests"
run_download "$work/fallback"
grep -q '^github vmlinux-arm64$' "$work/requests"
cmp "$work/fallback/vmlinux-arm64" "$work/github/vmlinux-arm64"
# Corrupted manifest is never trusted.
printf bad > "$work/gitee/SHA256SUMS-arm64.txt"
: > "$work/requests"
run_download "$work/pinned"
! grep -q '^gitee vmlinux-arm64$' "$work/requests"
# Explicitly selecting an unavailable or untrusted source must fail closed.
if TUNLET_DOWNLOAD_SOURCE=gitee run_download "$work/failure"; then exit 1; fi
VERIFY_PARALLEL=1 TUNLET_GUI_EVENTS=1 TUNLET_SETUP_CANCEL_FILE="$work/cancel" TUNLET_DOWNLOAD_SOURCE=github run_download "$work/parallel" > "$work/events"
grep -q 'TUNLET_SETUP:verified:kernel' "$work/events"
grep -q 'TUNLET_SETUP:verified:base' "$work/events"
cmp "$work/parallel/vmlinux-arm64" "$work/github/vmlinux-arm64"
cmp "$work/parallel/tunlet-base-arm64.tar.zst" "$work/github/tunlet-base-arm64.tar.zst"
export VERIFY_CANCEL=1 TUNLET_GUI_EVENTS=1 TUNLET_SETUP_CANCEL_FILE="$work/cancel" TUNLET_DOWNLOAD_SOURCE=github
run_download "$work/cancelled" > "$work/cancel-events" &
worker=$!
for attempt in {1..50}; do
  [[ -f "$work/vmlinux-arm64.cancel-started" && -f "$work/tunlet-base-arm64.tar.zst.cancel-started" ]] && break
  sleep 0.1
done
[[ -f "$work/vmlinux-arm64.cancel-started" && -f "$work/tunlet-base-arm64.tar.zst.cancel-started" ]]
touch "$work/cancel"
status=0
wait "$worker" || status=$?
[[ "$status" == 130 ]]
[[ ! -e "$work/cancelled/vmlinux-arm64" && ! -e "$work/cancelled/tunlet-base-arm64.tar.zst" ]]
printf 'Mirror selection, verified fallback and pinned manifest tests passed.\n'
