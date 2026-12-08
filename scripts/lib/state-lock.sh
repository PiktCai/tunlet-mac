#!/usr/bin/env bash

# Serialize filesystem mutations across setup, install, reclaim and uninstall.
# The kernel releases the lock even if a process is killed. Keep it outside the
# state directory so uninstall cannot unlink a lock held by another operation.
tunlet_state_lock() {
  local lock_root="/tmp/tunlet-locks.${UID}"
  local key lock_path
  key="$(printf '%s' "${STATE_DIR}" | shasum -a 256 | cut -c 1-32)"
  lock_path="${lock_root}/${key}.lock"
  [[ "${TUNLET_OPERATION_LOCK_PATH:-}" != "${lock_path}" ]] || return 0
  (umask 077; mkdir -p "${lock_root}")
  [[ -O "${lock_root}" && ! -L "${lock_root}" && ! -L "${lock_path}" ]] || {
    echo 'Invalid Tunlet operation lock path' >&2
    exit 1
  }
  chmod 700 "${lock_root}"
  umask 077
  if [[ "$(uname -s)" == Darwin ]]; then
    exec /usr/bin/lockf -k -t 0 "${lock_path}" \
      /usr/bin/env TUNLET_OPERATION_LOCK_PATH="${lock_path}" /bin/bash "$@"
  else
    exec flock -n "${lock_path}" \
      /usr/bin/env TUNLET_OPERATION_LOCK_PATH="${lock_path}" /bin/bash "$@"
  fi
}
