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

TPL="$ROOT/librechat/librechat.yaml.template"
YAML="$ROOT/librechat/librechat.yaml"
[[ -f "$TPL" ]] && sed "s/__PORT__/$port/g" "$TPL" > "$YAML" && echo "Regenerated $YAML"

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
[[ -n "${QWEN_API_KEY:-}" ]] && args+=(--api-key "$QWEN_API_KEY")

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

curl_auth=()
[[ -n "${QWEN_API_KEY:-}" ]] && curl_auth=(-H "Authorization: Bearer $QWEN_API_KEY")

deadline=$((SECONDS + QWEN_START_TIMEOUT))
while (( SECONDS < deadline )); do
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "llama-server exited before becoming healthy. See logs/llama-server.stderr.log"
        rm -f .qwen_pid
        exit 1
    fi
    if curl -sf "${curl_auth[@]}" "http://127.0.0.1:$port/v1/models" >/dev/null 2>&1; then
        echo "llama-server is healthy on http://127.0.0.1:$port"
        exit 0
    fi
    sleep "${QWEN_POLL_SECONDS:-2}"
done
echo "llama-server did not become healthy within ${QWEN_START_TIMEOUT}s. See logs/llama-server.stderr.log"
exit 1
