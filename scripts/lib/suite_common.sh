#!/usr/bin/env bash
# Shared helpers for start_suite.sh (sourced; also unit-tested by scripts/tests).

cyan()   { printf "\e[1;36m%s\e[0m\n" "$*"; }
green()  { printf "\e[1;32m%s\e[0m\n" "$*"; }
yellow() { printf "\e[1;33m%s\e[0m\n" "$*"; }
red()    { printf "\e[1;31m%s\e[0m\n" "$*"; }

# Prints the HTTP status line code of GET $1, or 000 when unreachable.
# `-w %{http_code}` already prints 000 on connection failure, so a failing curl
# must NOT append a second "000" (that produced "200000" for SSE endpoints,
# whose stream is held open until --max-time fires, and the readiness probe
# could never match 200).
up_http() {
  local url="$1" timeout_s="${2:-3}" token="${3:-}" code
  local auth=()
  # A token-gated endpoint (VOICE_API_TOKEN) answers 401 to an anonymous probe;
  # send the token so a correctly secured server is reported healthy (#227).
  [[ -n "$token" ]] && auth=(-H "Authorization: Bearer $token")
  code=$(curl -s --max-time "$timeout_s" "${auth[@]}" -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || true)
  echo "${code:-000}"
}

# ensure_voice_token STATE_DIR
# Secure by default (#22): the voice service refuses to run without VOICE_API_TOKEN.
# Keep any token the operator exported; otherwise create a random one once, store it
# owner-only in STATE_DIR/voice.token, and export it so docker compose (voice +
# LibreChat) and `mix phx.server` (SpeechController) all see the same secret.
ensure_voice_token() {
  local dir="$1" file="$1/voice.token"
  if [[ -z "${VOICE_API_TOKEN:-}" ]]; then
    if [[ ! -s "$file" ]]; then
      mkdir -p "$dir"
      ( umask 077; head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$file" )
    fi
    VOICE_API_TOKEN="$(cat "$file")"
  fi
  export VOICE_API_TOKEN
}

# qwen_state URL [API_KEY] -> prints "running" (200), "needs_key" (401/403: a keyed
# server answered, so the key is missing/wrong and NO second server may be started)
# or "down". The key is sent as a bearer token (#281).
qwen_state() {
  local code
  code=$(up_http "$1" "${SUITE_PROBE_TIMEOUT:-3}" "${2:-}")
  case "$code" in
    200) echo running ;;
    401|403) echo needs_key ;;
    *) echo down ;;
  esac
}

# wait_until_up NAME URL MAX_SECONDS [EXPECTED_CODE] [WATCH_PID] [BEARER_TOKEN]
# Fails fast when WATCH_PID (the process we just started) has already exited.
wait_until_up() {
  local name="$1" url="$2" max_s="$3" check_code="${4:-200}" watch_pid="${5:-}" token="${6:-}"
  local step="${SUITE_POLL_SECONDS:-5}" t=0
  while (( t < max_s )); do
    local code
    code=$(up_http "$url" "${SUITE_PROBE_TIMEOUT:-3}" "$token")
    if [[ "$code" == "$check_code" ]]; then
      green "  ✓ $name ready at $url ($(( t ))s)"
      return 0
    fi
    if [[ -n "$watch_pid" ]] && ! kill -0 "$watch_pid" 2>/dev/null; then
      red "  ✗ $name process exited before becoming ready (see logs)"
      return 1
    fi
    sleep "$step"
    t=$(( t + step ))
  done
  red "  ✗ $name did not come up within ${max_s}s"
  return 1
}
