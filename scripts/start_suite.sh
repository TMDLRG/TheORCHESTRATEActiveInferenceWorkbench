#!/usr/bin/env bash
# ============================================================================
# Active Inference Masterclass — unified suite launcher.
#
# Starts, in order, with readiness checks between each:
#   1. Qwen 3.6 llama-server          → http://127.0.0.1:8090
#   2. LibreChat Docker Compose stack → http://127.0.0.1:3080 (includes voice :7711/:7712)
#   3. LibreChat admin + API seeding  → scripts/librechat_bootstrap.py + tools/librechat_seed/seed.py
#   4. Phoenix Workbench              → http://127.0.0.1:4000
#
# Run from the repo root:
#   ./scripts/start_suite.sh
#
# Stop everything:
#   ./scripts/stop_suite.sh
#
# Each backend's PID / container is tracked so we can tear down cleanly.
# The script is idempotent: if a service is already up, it won't be restarted.
# ============================================================================
set -Eeuo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE_DIR="$ROOT/scripts/.suite"
LOG_DIR="$ROOT/scripts/.suite/logs"
mkdir -p "$STATE_DIR" "$LOG_DIR"

PHOENIX_PORT=${PHOENIX_PORT:-4000}
SPEAK_PORT=${SPEAK_PORT:-7712}
SPEECH_MCP_PORT=${SPEECH_MCP_PORT:-7711}
LIBRECHAT_PORT=${LIBRECHAT_PORT:-3080}
QWEN_PORT=${QWEN_PORT:-8090}

# shellcheck source=lib/suite_common.sh
source "$ROOT/scripts/lib/suite_common.sh"

ensure_voice_token "$STATE_DIR"

# ---------------------------------------------------------------------------
# 1. Qwen 3.6 (llama-server).  Loading 36 GB Q8 weights takes ~2 minutes.
# ---------------------------------------------------------------------------
cyan ">> [1/4] Starting Qwen 3.6…"
QWEN_URL="http://127.0.0.1:$QWEN_PORT/v1/models"
qwen_now="$(qwen_state "$QWEN_URL" "${QWEN_API_KEY:-}")"
if [[ "$qwen_now" == "running" ]]; then
  green "  ✓ Qwen already running on :$QWEN_PORT"
elif [[ "$qwen_now" == "needs_key" ]]; then
  # A keyed llama-server is already there; starting another one would fight it for
  # the port and 36 GB of RAM (#281). Tell the operator instead.
  red "  ✗ Qwen on :$QWEN_PORT answered 401/403: set QWEN_API_KEY to the key it was started with. Not starting a second server."
else
  if [[ -f "$ROOT/Qwen3.6/scripts/start_qwen.sh" ]]; then
    # start_qwen.sh is cross-platform, records the real llama-server PID in
    # Qwen3.6/.qwen_pid (stop_suite.sh uses stop_qwen.sh, not this wrapper pid)
    # and exits non-zero if the server dies or never becomes healthy.
    rm -f "$ROOT/Qwen3.6/.qwen_port"
    ( cd "$ROOT/Qwen3.6" && START_PORT="$QWEN_PORT" bash scripts/start_qwen.sh > "$LOG_DIR/qwen.log" 2>&1 ) &
    qwen_wrapper=$!
    echo "$qwen_wrapper" > "$STATE_DIR/qwen.pid"
    # start_qwen.sh moves to another port when this one is taken. Follow it, so
    # the probe (and the API key) goes to our server, not to whatever holds it.
    for _ in $(seq 1 50); do
      [[ -s "$ROOT/Qwen3.6/.qwen_port" ]] && break
      kill -0 "$qwen_wrapper" 2>/dev/null || break
      sleep 0.2
    done
    if [[ -s "$ROOT/Qwen3.6/.qwen_port" ]]; then
      QWEN_PORT="$(tr -dc '0-9' < "$ROOT/Qwen3.6/.qwen_port")"
      QWEN_URL="http://127.0.0.1:$QWEN_PORT/v1/models"
    fi
    yellow "  … Qwen starting (see $LOG_DIR/qwen.log). Loading 36 GB weights may take ~2 minutes."
    wait_until_up "Qwen" "$QWEN_URL" 240 200 "$qwen_wrapper" "${QWEN_API_KEY:-}" || { red "  Qwen did not start (tail of $LOG_DIR/qwen.log):"; tail -n 5 "$LOG_DIR/qwen.log" 2>/dev/null || true; red "  Suite continues but uber-help will be offline."; }
  else
    yellow "  Qwen start script not found at Qwen3.6/scripts/start_qwen.sh — skipping."
  fi
fi

# Test hook (scripts/tests): stop after step 1 so the Qwen branch can be exercised alone.
[[ "${SUITE_STOP_AFTER:-}" == "qwen" ]] && exit 0

# ---------------------------------------------------------------------------
# 2. (removed) — the voice service now lives inside the LibreChat Docker stack
#    as the `voice` container (Dockerfile in ClaudeSpeak/claude-voice-connector-http/).
#    docker compose up brings it online alongside LibreChat, MongoDB, etc.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# 3. LibreChat Docker stack: LibreChat + MongoDB + pgvector + Meilisearch +
#    rag_api + voice (Piper TTS over HTTP :7712 + MCP SSE :7711).
# ---------------------------------------------------------------------------
cyan ">> [2/4] Starting LibreChat Docker stack (includes voice service)…"
if [[ "$(up_http "http://127.0.0.1:$LIBRECHAT_PORT/")" == "200" ]]; then
  green "  ✓ LibreChat already running on :$LIBRECHAT_PORT"
else
  if command -v docker >/dev/null 2>&1 && [[ -f "$ROOT/Qwen3.6/librechat/docker-compose.yml" ]]; then
    # The overlay publishes the voice ports from these variables (#227).
    export SPEAK_PORT SPEECH_MCP_PORT
    LC_DIR="$ROOT/Qwen3.6/librechat"
    librechat_files "$LC_DIR"
    if ! { prepare_librechat "$LC_DIR" "$QWEN_PORT" && ( cd "$LC_DIR" && docker compose "${LIBRECHAT_FILES[@]}" up -d ); } > "$LOG_DIR/librechat.log" 2>&1; then
      red "  ✗ docker compose up failed. The chat and voice stack did not start (tail of $LOG_DIR/librechat.log):"
      tail -n 10 "$LOG_DIR/librechat.log"
      exit 1
    fi
    wait_until_up "LibreChat" "http://127.0.0.1:$LIBRECHAT_PORT/" 120 || red "  LibreChat startup timed out; full chat tab will show offline page. Its own log: docker logs LibreChat"
    wait_until_up "Speech HTTP (voice container)" "http://127.0.0.1:$SPEAK_PORT/healthz" 30 200 "" "${VOICE_API_TOKEN:-}" || yellow "  voice HTTP slow to start — Phoenix Narrator falls back to Web Speech."
    wait_until_up "Speech MCP  (voice container)" "http://127.0.0.1:$SPEECH_MCP_PORT/sse" 30 200 "" "${VOICE_API_TOKEN:-}" || yellow "  voice MCP slow to start — LibreChat speak~voice tool will attach late."
  else
    yellow "  Docker or compose file missing — skipping LibreChat."
  fi
fi

# ---------------------------------------------------------------------------
# 3b. LibreChat admin JWT + Mongo content (agents, prompts, RAG, memories, agents.json).
# ---------------------------------------------------------------------------
if [[ "$(up_http "http://127.0.0.1:$LIBRECHAT_PORT/")" == "200" ]] && command -v python3 >/dev/null 2>&1; then
  cyan ">> [2b/4] LibreChat bootstrap + API seeding (idempotent; the first start can take some minutes)…"
  export LC_BASE_URL="http://127.0.0.1:$LIBRECHAT_PORT"
  if ( cd "$ROOT" && python3 scripts/librechat_bootstrap.py >> "$LOG_DIR/librechat_bootstrap.log" 2>&1 ); then
    green "  ✓ librechat_bootstrap.py"
  else
    yellow "  ⚠ librechat_bootstrap.py failed — see $LOG_DIR/librechat_bootstrap.log"
  fi
  if ( cd "$ROOT" && python3 tools/librechat_seed/seed.py >> "$LOG_DIR/librechat_seed.log" 2>&1 ); then
    green "  ✓ tools/librechat_seed/seed.py"
  else
    yellow "  ⚠ tools/librechat_seed/seed.py failed — see $LOG_DIR/librechat_seed.log"
    # Its last lines say what is missing (chapter search, or everything after the failed step).
    tail -n 3 "$LOG_DIR/librechat_seed.log" | grep '^\[seed\]' | while IFS= read -r line; do yellow "    $line"; done || true
  fi
elif [[ "$(up_http "http://127.0.0.1:$LIBRECHAT_PORT/")" == "200" ]]; then
  yellow "  python3 not found — skipping LibreChat bootstrap/seed (install Python 3.11+)"
fi

# ---------------------------------------------------------------------------
# 4. Phoenix Workbench.  Mix boots in ~5 seconds.
# ---------------------------------------------------------------------------
cyan ">> [4/4] Starting Phoenix Workbench…"
if [[ "$(up_http "http://127.0.0.1:$PHOENIX_PORT/")" == "200" ]]; then
  green "  ✓ Phoenix already running on :$PHOENIX_PORT"
else
  # `cd` is its own statement on purpose: `cd x && mix … &` backgrounds a subshell,
  # so $! would be that wrapper and stop_suite.sh would leave mix running (#328).
  (
    cd "$ROOT/active_inference" || exit 1
    MIX_ENV=dev PORT=$PHOENIX_PORT mix phx.server > "$LOG_DIR/phoenix.log" 2>&1 &
    echo $! > "$STATE_DIR/phoenix.pid"
  )
  wait_until_up "Phoenix" "http://127.0.0.1:$PHOENIX_PORT/" 60 || { red "  Phoenix failed to start. Check $LOG_DIR/phoenix.log"; exit 1; }
fi

echo
green "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
green " Active Inference Masterclass is live."
green "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
cyan "  Learn hub         : http://127.0.0.1:$PHOENIX_PORT/learn"
cyan "  Workbench         : http://127.0.0.1:$PHOENIX_PORT/"
cyan "  Full chat         : http://127.0.0.1:$LIBRECHAT_PORT/"
cyan "  Qwen API          : http://127.0.0.1:$QWEN_PORT/v1/models"
cyan "  Speech TTS (HTTP) : http://127.0.0.1:$SPEAK_PORT/healthz"
cyan "  Speech MCP (SSE)  : http://127.0.0.1:$SPEECH_MCP_PORT/sse"
echo
cyan "  Logs              : $LOG_DIR/"
cyan "  Stop              : $ROOT/scripts/stop_suite.sh"
echo
