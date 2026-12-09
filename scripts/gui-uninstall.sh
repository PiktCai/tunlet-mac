#!/bin/bash
# Reset the standalone GUI's shared runtime state, leaving the app bundle intact.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_ROOT="$HOME/Library/Application Support/Tunlet"
STATE_DIR="${TUNLET_STATE_DIR:?Missing GUI state path}"
PROXY_ROOT="$HOME/Library/Application Support/TunletGUI"
[[ "$STATE_DIR" == "$INSTALL_ROOT/state" && ! -L "$INSTALL_ROOT" && ! -L "$STATE_DIR" ]] || {
  echo 'Refusing to delete an unexpected state path.' >&2; exit 1
}
source "$ROOT/scripts/lib/state-lock.sh"
tunlet_state_lock "$0" "$@"
# The UI restores its own proxy lease before starting cleanup. Never discard
# recovery data or stop its local SOCKS server while the proxy is still owned.
[[ ! -e "$PROXY_ROOT/gui-proxy-lease.json" ]] || {
  echo 'Restore the system proxy before removing runtime data.' >&2; exit 1
}
# The legacy migration marker is the CLI's record of a retained Apple
# Container runtime. The GUI must not erase that record or manage its resources.
for candidate in "$STATE_DIR" "$INSTALL_ROOT"/.gui-previous.*; do
  if [[ -f "$candidate/legacy-container-runtime" ]]; then
    echo 'Legacy Tunlet container runtime remains; use the CLI uninstall first.' >&2
    exit 1
  fi
done
TUNLET_RUNTIME=microvm bash "$ROOT/scripts/stop.sh"
# The bundled helper removes only Tunlet's own Keychain service entries.
"$ROOT/bundled-bin/tunlet-credentials" delete-all
rm -rf -- "$STATE_DIR"
if [[ -d "$INSTALL_ROOT" ]]; then
  for candidate in "$INSTALL_ROOT"/.gui-setup.* "$INSTALL_ROOT"/.gui-previous.*; do
    [[ -d "$candidate" && ! -L "$candidate" ]] || continue
    rm -rf -- "$candidate"
  done
  rmdir "$INSTALL_ROOT" 2>/dev/null || true
fi
# Other apps, repositories, shared CLI program files, and proxy clients are untouched.
rmdir "$PROXY_ROOT" 2>/dev/null || true
echo 'Tunlet runtime and local data removed.'
