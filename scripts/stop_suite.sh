#!/usr/bin/env bash
# Stop every service started by start_suite.sh.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="$ROOT/scripts/.suite"

FAILED=0

# Running, and not merely a dead process its parent has yet to reap (a zombie
# still answers `kill -0`).
is_alive() {
  local state=""
  kill -0 "$1" 2>/dev/null || return 1
  if [[ -r "/proc/$1/stat" ]]; then
    state=$(sed 's/.*) //' "/proc/$1/stat" 2>/dev/null)
  else
    state=$(ps -o stat= -p "$1" 2>/dev/null)
  fi
  [[ "$state" != Z* ]]
}

# TERM, wait up to SUITE_STOP_GRACE seconds, then KILL. Succeeds only once the
# process is really gone.
end_process() {
  local pid="$1" i
  kill "$pid" 2>/dev/null || true
  for (( i = 0; i < ${SUITE_STOP_GRACE:-10} * 5; i++ )); do
    is_alive "$pid" || return 0
    sleep 0.2
  done
  kill -9 "$pid" 2>/dev/null || true
  for (( i = 0; i < 25; i++ )); do
    is_alive "$pid" || return 0
    sleep 0.2
  done
  return 1
}

# The pid file is removed only when the process is confirmed dead, so a failed
# stop can be retried (#328).
stop_pid() {
  local name="$1" file="$2"
  [[ -f "$file" ]] || return 0
  local pid
  pid=$(cat "$file")
  if [[ "$pid" =~ ^[0-9]+$ ]] && is_alive "$pid"; then
    if ! end_process "$pid"; then
      echo "  FAILED to stop $name (pid=$pid); keeping $file"
      FAILED=1
      return 0
    fi
    echo "  stopped $name (pid=$pid)"
  fi
  rm -f "$file"
}

# PIDs listening on TCP port $1 (POSIX).
port_pids() {
  if command -v lsof >/dev/null 2>&1; then
    lsof -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null
  elif command -v ss >/dev/null 2>&1; then
    ss -Hltnp "sport = :$1" 2>/dev/null | grep -o 'pid=[0-9]*' | cut -d= -f2
  elif command -v fuser >/dev/null 2>&1; then
    fuser "$1/tcp" 2>/dev/null | tr -s ' ' '\n'
  fi
}

# Also end anything still bound to our ports.
kill_port() {
  local port="$1" name="$2" pid
  if command -v powershell >/dev/null 2>&1; then
    powershell -Command "Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess | ForEach-Object { Stop-Process -Id \$_ -Force -ErrorAction SilentlyContinue }" 2>/dev/null || true
  else
    for pid in $(port_pids "$port" | sort -u); do
      # A published container port is held by the engine's proxy; leave that to
      # `compose stop`, killing it would break the engine.
      case "$(ps -o comm= -p "$pid" 2>/dev/null)" in
        *docker*|*podman*|*rootlessport*|*slirp4netns*|*pasta*|*conmon*) continue ;;
      esac
      if end_process "$pid"; then
        echo "  stopped process on :$port for $name (pid=$pid)"
      else
        echo "  FAILED to stop pid=$pid on :$port ($name)"
        FAILED=1
      fi
    done
  fi
  echo "  ensured :$port free for $name"
}

stop_pid "Phoenix"     "$STATE_DIR/phoenix.pid"
stop_pid "Speech HTTP" "$STATE_DIR/speech_http.pid"
stop_pid "Speech MCP"  "$STATE_DIR/speech_mcp.pid"
stop_pid "ClaudeSpeak" "$STATE_DIR/claudespeak.pid"   # legacy
# The wrapper pid in qwen.pid is only the launcher subshell; llama-server's own
# pid lives in Qwen3.6/.qwen_pid and is stopped by stop_qwen.sh.
rm -f "$STATE_DIR/qwen.pid"
if [[ -f "$ROOT/Qwen3.6/scripts/stop_qwen.sh" ]]; then
  bash "$ROOT/Qwen3.6/scripts/stop_qwen.sh" || true
fi

if [[ -f "$ROOT/Qwen3.6/librechat/docker-compose.yml" ]] && command -v docker >/dev/null 2>&1; then
  ( cd "$ROOT/Qwen3.6/librechat" && docker compose -f docker-compose.yml -f ../compose.librechat-workshop.yml stop 2>/dev/null || true )
  echo "  stopped LibreChat Docker stack"
fi

# Also kill any orcworkbench Docker container from the root compose (prod release).
if command -v docker >/dev/null 2>&1 && [[ -f "$ROOT/docker-compose.yml" ]]; then
  ( cd "$ROOT" && docker compose stop 2>/dev/null || true )
fi

kill_port "${PHOENIX_PORT:-4000}" "Phoenix"
kill_port "${SPEAK_PORT:-7712}" "Speech HTTP"
kill_port "${SPEECH_MCP_PORT:-7711}" "Speech MCP"
kill_port "${QWEN_PORT:-8090}" "Qwen"

# Optional nuclear option: sweep *every* BEAM / epmd process on the machine.
# This also kills unrelated Elixir work, so it is opt-in (--sweep-beam). The
# port kills above normally release Mnesia locks; use the flag only when a
# stalled `mix phx.server` that never opened :4000 is holding them.
if [[ "${1:-}" == "--sweep-beam" ]]; then
  if command -v powershell >/dev/null 2>&1; then
    powershell -Command "Get-Process -Name 'beam','beam.smp','erl','erlsrv','werl','epmd' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue" 2>/dev/null || true
    echo "  swept any lingering BEAM/erl/epmd processes"
  elif command -v pkill >/dev/null 2>&1; then
    pkill -f "beam.smp" 2>/dev/null || true
    pkill -x "erl" 2>/dev/null || true
    pkill -x "epmd" 2>/dev/null || true
    echo "  swept any lingering BEAM/erl/epmd processes"
  fi
fi

if (( FAILED )); then
  echo "Suite stop INCOMPLETE: see the FAILED lines above."
  exit 1
fi
echo "Suite stopped."
