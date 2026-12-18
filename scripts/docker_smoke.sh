#!/usr/bin/env bash
# Build the release image, run it, and check what the audit said was broken:
# it builds (#25), runs unprivileged, ships LICENSE/NOTICE (#139), serves the
# Jido knowledge base (#138) and all 15 labs (#47), and the compose healthcheck
# command works (#48).
#   scripts/docker_smoke.sh [IMAGE_TAG]      (CLI: $CONTAINER_CLI, default docker)
set -euo pipefail
CLI="${CONTAINER_CLI:-docker}"
TAG="${1:-orcworkbench:smoke}"
NAME="orcworkbench-smoke-$$"
PORT="${SMOKE_PORT:-4041}"
# `pwd -W` (Git Bash) gives C:/...: with MSYS_NO_PATHCONV a /c/... path reaches docker.exe
# unconverted, and the build failed with "unable to prepare context". Elsewhere: pwd.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
export MSYS_NO_PATHCONV=1

# -v: the image declares VOLUME /data, so `run` made an anonymous volume; drop it too.
cleanup() { "$CLI" rm -f -v "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

[[ "${SKIP_BUILD:-0}" == "1" ]] || "$CLI" build -t "$TAG" -f "$ROOT/Dockerfile" "$ROOT"

"$CLI" run -d --name "$NAME" -p "127.0.0.1:$PORT:4000" \
  -e SECRET_KEY_BASE="$(head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n')" -e PHX_HOST=localhost "$TAG" >/dev/null

for _ in $(seq 1 60); do
  curl -sf "http://127.0.0.1:$PORT/" >/dev/null && break
  sleep 2
done

fail=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }
check "root serves 200"                 'curl -sf "http://127.0.0.1:$PORT/" >/dev/null'
check "runs unprivileged (uid != 0)"    '[[ "$("$CLI" exec "$NAME" id -u)" != "0" ]]'
check "compose healthcheck command works" '"$CLI" exec "$NAME" sh -c "wget -q -O /dev/null http://127.0.0.1:4000/"'
check "LICENSE, NOTICE, jido-LICENSE shipped" '"$CLI" exec "$NAME" sh -c "test -s /licenses/LICENSE && test -s /licenses/NOTICE && test -s /licenses/jido-LICENSE"'
# Capture the page first: `curl | grep -q` under pipefail fails whenever grep exits before
# curl finished writing (SIGPIPE), which made this check flaky on fast runners.
JIDO_HTML="$(curl -s "http://127.0.0.1:$PORT/guide/jido")"
check "/guide/jido renders the knowledge base" 'grep -q "00-philosophy" <<<"$JIDO_HTML" && ! grep -q "not found" <<<"$JIDO_HTML"'
check "all learning labs are served (15)" '[[ "$("$CLI" exec "$NAME" sh -c "ls /app/lib/workbench_web-*/priv/static/learninglabs/*.html | wc -l")" -ge 15 ]]'
check "a CBT lab is reachable over HTTP" 'curl -sf "http://127.0.0.1:$PORT/learninglabs/cbt_module_01_surprise.html" >/dev/null'
check "book attribution is served"      'curl -sf "http://127.0.0.1:$PORT/book/NOTICE.md" >/dev/null'
exit $fail
