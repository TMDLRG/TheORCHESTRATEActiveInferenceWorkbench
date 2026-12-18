#!/usr/bin/env bash
# Smoke tests for the local Qwen server via curl.
# Proves: GET /v1/models answers 200 with a model list; reasoning mode puts its reasoning in
# reasoning_content (or a raw <think> block) and answers 391; direct mode answers Paris with
# no reasoning at all. Each check reads its own response and HTTP status, never the whole
# log, so one answer cannot pass a check meant for another (#80). Exits 1 if any check fails
# or the server cannot be reached.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PORT="${PORT:-$(cat .qwen_port 2>/dev/null || echo 8090)}"
HOST="${HOST:-http://127.0.0.1:$PORT}"
# start_qwen.sh --api-key support: send QWEN_API_KEY when set.
# curl with the key (if any) on stdin, never in argv where `ps` shows it (#327).
kcurl() {
  local key="${QWEN_API_KEY:-}"
  [[ -n "$key" ]] || { curl "$@"; return; }
  key="${key//\\/\\\\}"
  printf 'header = "Authorization: Bearer %s"\n' "${key//\"/\\\"}" | curl -K - "$@"
}
OUT="$ROOT/logs/api-proof.txt"
mkdir -p "$ROOT/logs"
RESP="$(mktemp -d)"
trap 'rm -rf "$RESP"' EXIT
FAILED=0

echo "=== $(date -Iseconds) — Direct API proof against $HOST ===" | tee "$OUT"

# request NAME TITLE PATH [JSON]: the body goes to $RESP/NAME and the HTTP status to
# $RESP/NAME.code (000 = no answer); both are shown and logged.
request() {
  local name="$1" title="$2" path="$3" data="${4:-}" code
  echo ""                                       | tee -a "$OUT"
  echo "--- $title ---"                         | tee -a "$OUT"
  if [[ -n "$data" ]]; then
    code=$(kcurl -s -o "$RESP/$name" -w '%{http_code}' "$HOST$path" -H "Content-Type: application/json" -d "$data")
  else
    code=$(kcurl -s -o "$RESP/$name" -w '%{http_code}' "$HOST$path")
  fi
  echo "${code:-000}" > "$RESP/$name.code"
  touch "$RESP/$name"
  { cat "$RESP/$name"; echo ""; echo "(HTTP ${code:-000})"; } | tee -a "$OUT"
}

# field FILE NAME: the string value of the first "NAME": "..." in FILE (JSON escapes kept), or
# nothing. "content" does not match "reasoning_content": the quote before the name must be there.
field() {
  tr -d '\r\n' < "$1" | grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\"" | head -n 1 |
    sed -E "s/^\"$2\"[[:space:]]*:[[:space:]]*\"//; s/\"\$//"
}

check() {  # check CONDITION_STATUS PASS_TEXT FAIL_TEXT
  if [[ "$1" == 0 ]]; then
    echo "PASS: $2" | tee -a "$OUT"
  else
    echo "FAIL: $3" | tee -a "$OUT"
    FAILED=$((FAILED + 1))
  fi
}

request models "GET /v1/models" /v1/models

# Reasoning (enable_thinking=true) — expect <think>...</think> block.
request on "POST /v1/chat/completions (REASONING ON)" /v1/chat/completions '{
        "model": "Qwen3.6-35B-A3B-Q8_0",
        "messages": [{"role":"user","content":"What is 17 * 23? Think step by step, then give ONLY the final number."}],
        "max_tokens": 2048,
        "temperature": 1.0,
        "top_p": 0.95,
        "chat_template_kwargs": {"enable_thinking": true}
      }'

# Direct (enable_thinking=false) — expect no <think> block.
request off "POST /v1/chat/completions (REASONING OFF)" /v1/chat/completions '{
        "model": "Qwen3.6-35B-A3B-Q8_0",
        "messages": [{"role":"user","content":"What is the capital of France? Answer in one word."}],
        "max_tokens": 64,
        "temperature": 0.7,
        "top_p": 0.8,
        "chat_template_kwargs": {"enable_thinking": false}
      }'

echo ""                                         | tee -a "$OUT"
echo "--- Pass/fail check ---"                  | tee -a "$OUT"

code=$(cat "$RESP/models.code")
[[ "$code" == 200 ]] && grep -q '"data"' "$RESP/models" && grep -q '"id"' "$RESP/models"
check $? "GET /v1/models answered 200 with a model list" "GET /v1/models answered HTTP $code, not 200 with a model list"

# llama-server's Qwen3 reasoning parser extracts <think>...</think> into reasoning_content.
# Either form (raw <think> OR reasoning_content) proves reasoning mode.
code=$(cat "$RESP/on.code"); reasoning=$(field "$RESP/on" reasoning_content); content=$(field "$RESP/on" content)
[[ "$code" == 200 && ( -n "$reasoning" || "$content" == *"<think>"* ) ]]
check $? "reasoning mode returned its reasoning (reasoning_content or <think>)" \
         "reasoning mode (HTTP $code) returned neither reasoning_content nor <think>"
[[ "$code" == 200 && "$content$reasoning" == *391* ]]
check $? "reasoning mode produced 391 (in its reasoning or its final answer)" "reasoning mode (HTTP $code) produced no 391"
# On a slow machine the 2048-token limit can end the reasoning before the final answer: then
# 391 is in the reasoning only and "content" is empty. Say so, rather than let the line above
# read as "the model answered".
if [[ "$code" == 200 && -z "$content" ]]; then
  echo "NOTE: reasoning mode returned no final answer (finish_reason: $(field "$RESP/on" finish_reason)); 391 is in its reasoning only. Raise max_tokens to see the answer." | tee -a "$OUT"
fi

# Direct mode must NOT have a reasoning_content field (other than empty), nor a <think> block.
code=$(cat "$RESP/off.code"); reasoning=$(field "$RESP/off" reasoning_content); content=$(field "$RESP/off" content)
[[ "$code" == 200 && -z "$reasoning" && "$content" != *"<think>"* ]]
check $? "direct mode returned no reasoning" "direct mode (HTTP $code) did not answer without reasoning (reasoning_content or <think> seen, or no answer)"
[[ "$code" == 200 ]] && grep -qi paris <<<"$content"
check $? "direct mode returned 'Paris'" "direct mode (HTTP $code) did not return 'Paris' in its content"

# A smoke test must be enforceable: exit non-zero if any check failed or the
# server was unreachable.
if (( FAILED )); then
    echo "Smoke test FAILED: $FAILED of 5 checks (see $OUT)" >&2
    exit 1
fi
echo "Smoke test passed: 5 of 5 checks"
exit 0
