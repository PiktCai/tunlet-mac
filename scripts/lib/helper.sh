#!/usr/bin/env bash
# Keep authentication and SMS data off argv. Never send local control requests
# through a configured HTTP proxy or follow redirects.
tunlet_helper() {
  local path="$1" timeout="$2" token="$3" code="${4:-}"
  [[ "$token" =~ ^[a-zA-Z0-9._-]+$ ]] || return 1
  [[ -z "$code" || "$code" =~ ^[0-9]{4,8}$ ]] || return 1
  {
    printf 'header = "Authorization: Bearer %s"\n' "$token"
    if [[ "$path" != status ]]; then printf 'request = "POST"\n'; fi
    if [[ -n "$code" ]]; then
      printf 'header = "Content-Type: application/json"\n'
      printf 'data = "{\\"smsCode\\":\\"%s\\"}"\n' "$code"
    fi
  } | curl -q --noproxy '*' --fail --silent --show-error --connect-timeout 2 \
      --max-time "$timeout" --config - "http://127.0.0.1:54680/$path"
}

tunlet_helper_status() {
  local response value
  response="$(tunlet_helper status 3 "$1" 2>/dev/null)" || return 1
  value="$(printf '%s' "$response" | /usr/bin/plutil -extract connected raw -expect bool -o - - 2>/dev/null)" || return 1
  case "$value" in
    true) printf connected ;;
    false)
      # A degraded transport or a failed SDK query cannot confirm logout.
      local state sdk_code
      state="$(printf '%s' "$response" | /usr/bin/plutil -extract status raw -expect string -o - - 2>/dev/null)" || return 1
      [[ "$state" == disconnected ]] || return 1
      sdk_code="$(printf '%s' "$response" | /usr/bin/plutil -extract sdkCode raw -expect integer -o - - 2>/dev/null)" || return 1
      [[ "$sdk_code" == 0 ]] || return 1
      printf disconnected ;;
    *) return 1 ;;
  esac
}
