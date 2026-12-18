#!/usr/bin/env bash
# Bash equivalent of start_qwen.ps1 (Linux, macOS, WSL, Git Bash).
#
# Binary lookup: $LLAMA_SERVER_BIN, then llama.cpp-bin/llama-server[.exe], then
# `llama-server` on PATH. The server binds loopback unless QWEN_HOST is set; set
# QWEN_API_KEY to require a bearer key (the model endpoint is otherwise open to
# anything that can reach the port). Exits non-zero if the server dies or does
# not become healthy within QWEN_START_TIMEOUT seconds (default 600).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

START_PORT="${START_PORT:-8090}"
CTX_SIZE="${CTX_SIZE:-524288}"
NGL="${NGL:-20}"
NCPUMOE="${NCPUMOE:-999}"
QUANT="${QUANT:-Q8_0}"
KV_CACHE_TYPE="${KV_CACHE_TYPE:-q8_0}"
YARN_ORIG_CTX="${YARN_ORIG_CTX:-262144}"
NO_YARN="${NO_YARN:-0}"
KV_OFFLOAD="${KV_OFFLOAD:-0}"

MODEL="$ROOT/models/Qwen3.6-35B-A3B-${QUANT}.gguf"
QWEN_HOST="${QWEN_HOST:-127.0.0.1}"
QWEN_START_TIMEOUT="${QWEN_START_TIMEOUT:-600}"

BIN="${LLAMA_SERVER_BIN:-}"
if [[ -z "$BIN" ]]; then
    for cand in "$ROOT/llama.cpp-bin/llama-server" "$ROOT/llama.cpp-bin/llama-server.exe"; do
        [[ -f "$cand" ]] && { BIN="$cand"; break; }
    done
fi
[[ -z "$BIN" ]] && BIN="$(command -v llama-server || true)"
[[ -f "$MODEL" ]] || { echo "Missing model: $MODEL (run scripts/download_model.sh)"; exit 1; }
[[ -n "$BIN" && -e "$BIN" ]] || { echo "Missing llama-server binary (set LLAMA_SERVER_BIN or place it in $ROOT/llama.cpp-bin/)"; exit 1; }

# True when something already listens on 127.0.0.1:$1 (pure bash, no powershell).
port_busy() {
    (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

port="$START_PORT"
while port_busy "$port"; do
    echo "Port $port busy; trying $((port+1))"
    port=$((port+1))
    [[ $port -gt $((START_PORT+50)) ]] && { echo "No free port found"; exit 1; }
done
echo -n "$port" > .qwen_port
echo "Selected port: $port"

# The template is the one tracked in the repository (Qwen3.6/librechat.yaml.template), the
# same one the suite's launchers use. librechat/ is a separate, untracked LibreChat checkout:
# a template left there by an earlier version would overwrite the file with stale settings
# (no voice token header, no Qwen key), so it is not read.
TPL="$ROOT/librechat.yaml.template"
YAML="$ROOT/librechat/librechat.yaml"
if [[ -f "$TPL" && -d "$ROOT/librechat" ]]; then
  sed "s/__PORT__/$port/g" "$TPL" > "$YAML" && echo "Regenerated $YAML"
fi

mkdir -p "$ROOT/logs"

args=(
  -m "$MODEL"
  --host "$QWEN_HOST"
  --port "$port"
  --ctx-size "$CTX_SIZE"
  --parallel 1
  --n-cpu-moe "$NCPUMOE"
  -ngl "$NGL"
  --jinja
  --alias "Qwen3.6-35B-A3B-${QUANT}"
  --cache-type-k "$KV_CACHE_TYPE"
  --cache-type-v "$KV_CACHE_TYPE"
  --flash-attn on
  --log-file "$ROOT/logs/llama-server.log"
  --metrics
)

[[ "$KV_OFFLOAD" == "0" ]] && args+=(--no-kv-offload)
# The key goes in an owner-only file, not on the command line: `ps` shows argv to
# every local user for as long as the server runs (#327). Removed on exit.
if [[ -n "${QWEN_API_KEY:-}" ]]; then
  key_file="$ROOT/.qwen_api_key"
  rm -f "$key_file"
  ( umask 077; printf '%s\n' "$QWEN_API_KEY" > "$key_file" )
  trap 'rm -f "$key_file"' EXIT
  args+=(--api-key-file "$key_file")
fi

if [[ "$NO_YARN" == "0" && "$CTX_SIZE" -gt "$YARN_ORIG_CTX" ]]; then
  scale=$(awk -v a="$CTX_SIZE" -v b="$YARN_ORIG_CTX" 'BEGIN { printf "%.4f", a/b }')
  args+=(--rope-scaling yarn --rope-scale "$scale" --yarn-orig-ctx "$YARN_ORIG_CTX")
  echo "YaRN enabled: rope-scale=$scale (orig-ctx=$YARN_ORIG_CTX, target=$CTX_SIZE)"
fi

nohup "$BIN" "${args[@]}" \
  > "$ROOT/logs/llama-server.stdout.log" \
  2> "$ROOT/logs/llama-server.stderr.log" &

pid=$!
echo "$pid" > .qwen_pid
echo "llama-server PID $pid; waiting for /v1/models (up to ${QWEN_START_TIMEOUT}s)..."

# Anonymous first; the key is only sent (on stdin) if the server asks for it.
healthy() {
  local url="http://127.0.0.1:$port/v1/models" code key
  code=$(curl -s -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)
  [[ "$code" == 200 ]] && return 0
  [[ -n "${QWEN_API_KEY:-}" && ( "$code" == 401 || "$code" == 403 ) ]] || return 1
  key="${QWEN_API_KEY//\\/\\\\}"
  printf 'header = "Authorization: Bearer %s"\n' "${key//\"/\\\"}" | curl -K - -sf "$url" >/dev/null 2>&1
}

deadline=$((SECONDS + QWEN_START_TIMEOUT))
while (( SECONDS < deadline )); do
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "llama-server exited before becoming healthy. See logs/llama-server.stderr.log"
        rm -f .qwen_pid
        exit 1
    fi
    if healthy; then
        echo "llama-server is healthy on http://127.0.0.1:$port"
        exit 0
    fi
    sleep "${QWEN_POLL_SECONDS:-2}"
done
echo "llama-server did not become healthy within ${QWEN_START_TIMEOUT}s. See logs/llama-server.stderr.log"
exit 1
