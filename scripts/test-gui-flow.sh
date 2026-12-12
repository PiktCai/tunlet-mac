#!/bin/bash
# Test UI protocol with synthetic authentication only; no VM or network changes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/core/scripts/lib" "$work/state/bin" "$work/state/microvm" "$work/tools"
cp "$ROOT/scripts/start.sh" "$work/core/scripts/"
cp "$ROOT/tunlet" "$work/core/"
cp "$ROOT/scripts/lib/helper.sh" "$ROOT/scripts/lib/ui.sh" "$work/core/scripts/lib/"
cat > "$work/core/scripts/lib/microvm.sh" <<'LIB'
tunlet_vm_running() { [[ "${MOCK_RUNNING:-0}" == 1 ]]; }
tunlet_vm_start() {
  test -s "$1/helper.env"
  if [[ "$FIXTURE_SPACES" == 1 ]]; then
    grep -Fqx 'ATRUST_PASSWORD="  "abc"  "' "$1/helper.env"
  fi
}
tunlet_vm_stop() { :; }
tunlet_vm_logs() { :; }
LIB
cat > "$work/core/scripts/lib/state-lock.sh" <<'LIB'
tunlet_state_lock() { :; }
LIB
cat > "$work/tools/curl" <<'MOCK'
#!/bin/sh
config="$(cat)"
case "$*" in *123456*|*Bearer*) exit 9 ;; esac
case "$*" in *--max-time*--config*) ;; *) exit 8 ;; esac
case "$config" in *"Authorization: Bearer "*) ;; *) exit 7 ;; esac
case "$*" in
  */status)
    case "$STATUS" in
      timeout) exit 28 ;;
      broken) printf '{"connected":true' ;;
      string) printf '{"connected":"true"}' ;;
      yes) printf '{"connected": true}' ;;
      degraded) printf '{"connected":false,"status":"degraded","sdkCode":0}' ;;
      sdkerror) printf '{"connected":false,"status":"disconnected","sdkCode":-1}' ;;
      *) printf '{"connected":false,"status":"disconnected","sdkCode":0}' ;;
    esac ;;
  */connect) printf '{"pendingSms":true}' ;;
  */submit-sms)
    case "$config" in
      *123456*) printf '{"connected":true}' ;;
      *) printf '{"connected":false,"status":"disconnected","sdkCode":0}' ;;
    esac ;;
  *) exit 1 ;;
esac
MOCK
cat > "$work/state/bin/tunlet-credentials" <<'MOCK'
#!/bin/sh
case "$1" in
  read) if [ -n "${READ_SENTINEL:-}" ]; then touch "$READ_SENTINEL"; printf "unexpected-saved-password"; else exit 1; fi ;;
  save) if [ -n "${SAVE_SENTINEL:-}" ]; then touch "$SAVE_SENTINEL"; fi; test "$(cat)" = "fixture-password" ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$work/tools/curl" "$work/state/bin/tunlet-credentials"
export FIXTURE_SPACES=0
export PATH="$work/tools:/usr/bin:/bin:/usr/sbin:/sbin"
export TUNLET_STATE_DIR="$work/state" TUNLET_GUI_EVENTS=1 TUNLET_LANG=en
output="$(printf 'vpn.example.test\nfixture-user\nfixture-password\n123456\n1\n' | bash "$work/core/scripts/start.sh")"
events="$(grep '^TUNLET_EVENT:' <<< "$output")"
expected=$'TUNLET_EVENT:keychain\nTUNLET_EVENT:password\nTUNLET_EVENT:starting\nTUNLET_EVENT:authenticating\nTUNLET_EVENT:sms\nTUNLET_EVENT:save\nTUNLET_EVENT:connected'
[[ "$events" == "$expected" ]]
! grep -q 'fixture-password\|123456' <<< "$output"
[[ "$(cat "$work/state/server")" == https://vpn.example.test ]]
echo 'Synthetic GUI authentication protocol passed (password, SMS, save, connected).'

# The explicit onboarding password bypasses Keychain reads. A closed or empty
# GUI save response must not create a saved credential.
export READ_SENTINEL="$work/read-called"
output="$(printf 'vpn.example.test\nfixture-user\nfixture-password\n123456\n3\n' | TUNLET_GUI_MANUAL_PASSWORD=1 bash "$work/core/scripts/start.sh")"
[[ ! -e "$READ_SENTINEL" ]]
[[ "$(grep '^TUNLET_EVENT:' <<< "$output")" == "$expected" ]]
! grep -q 'fixture-password\|123456' <<< "$output"
echo 'Explicit first-run password protocol passed.'

export SAVE_SENTINEL="$work/save-called"
for response in '' $'\n'; do
  output="$(printf 'vpn.example.test\nfixture-user\nfixture-password\n123456\n%s' "$response" | TUNLET_GUI_MANUAL_PASSWORD=1 bash "$work/core/scripts/start.sh")"
  [[ ! -e "$SAVE_SENTINEL" ]]
  [[ "$(grep '^TUNLET_EVENT:' <<< "$output")" == "$expected" ]]
done
echo 'Missing GUI save consent does not store password.'

export FIXTURE_SPACES=1
printf 'vpn.example.test\nfixture-user\n  "abc"  \n123456\n3\n' | TUNLET_GUI_MANUAL_PASSWORD=1 bash "$work/core/scripts/start.sh" >/dev/null
echo 'Literal whitespace and quotes preserved in guest envelope.'
export MOCK_RUNNING=1
check_status() {
  STATUS="$1" "$work/core/tunlet" status | grep -qx "TUNLET_STATUS:$2"
}
check_status degraded unknown
check_status sdkerror unknown
check_status timeout unknown
check_status broken unknown
check_status string unknown
check_status yes connected
check_status no disconnected
rm "$work/state/helper-token"
check_status yes unknown
echo 'Status timeout, invalid response, missing token and confirmed transitions passed.'
