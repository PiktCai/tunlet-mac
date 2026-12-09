#!/usr/bin/env bash
# GUI-only events are fixed identifiers, never raw command output or credentials.
tunlet_setup_event() {
  [[ "${TUNLET_GUI_EVENTS:-0}" == 1 ]] || return 0
  printf '\nTUNLET_SETUP:%s\n' "$1"
}
tunlet_check_setup_cancel() {
  if [[ -n "${TUNLET_SETUP_CANCEL_FILE:-}" && -f "$TUNLET_SETUP_CANCEL_FILE" ]]; then
    tunlet_setup_event 'stage:cancelled'
    exit 130
  fi
}
tunlet_progress_download() {
  local kind="$1" source="$2" total="$3" output="$4"
  shift 4
  if [[ "${TUNLET_GUI_EVENTS:-0}" != 1 ]]; then
    "$@"
    return
  fi
  tunlet_check_setup_cancel
  local pid bytes=0 code=0
  tunlet_setup_event "download:$kind:$source:0:$total"
  "$@" --silent --show-error &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [[ -n "${TUNLET_SETUP_CANCEL_FILE:-}" && -f "$TUNLET_SETUP_CANCEL_FILE" ]]; then
      kill -TERM "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      tunlet_check_setup_cancel
    fi
    if [[ -f "$output" ]]; then bytes="$(wc -c < "$output" | tr -d '[:space:]')"; fi
    tunlet_setup_event "download:$kind:$source:$bytes:$total"
    sleep 1
  done
  wait "$pid" || code=$?
  if [[ -f "$output" ]]; then bytes="$(wc -c < "$output" | tr -d '[:space:]')"; fi
  tunlet_setup_event "download:$kind:$source:$bytes:$total"
  tunlet_check_setup_cancel
  return "$code"
}
