#!/usr/bin/env bash
# One-shot: stop everything, re-start the model server, bring LibreChat up
# (with the workshop overlay, exactly as scripts/start_suite.sh does).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# shellcheck source=../../scripts/lib/suite_common.sh
source "$ROOT/../scripts/lib/suite_common.sh"

LC_DIR="$ROOT/librechat"
OVERLAY="$ROOT/compose.librechat-workshop.yml"
librechat_files "$LC_DIR"
compose() { (cd "$LC_DIR" && docker compose "${LIBRECHAT_FILES[@]}" "$@"); }

have_librechat=0
if [[ -f "$LC_DIR/docker-compose.yml" && -f "$OVERLAY" ]] && command -v docker >/dev/null 2>&1; then
    have_librechat=1
    # The overlay needs it, for `down` as much as for `up`. The suite's own token, so
    # that a running Phoenix can still use the voice service (#48).
    ensure_voice_token "$ROOT/../scripts/.suite"
else
    echo "NOTE: LibreChat compose files or docker not found; restarting llama-server only." >&2
fi

echo "== Stopping any existing llama-server =="
bash "$ROOT/scripts/stop_qwen.sh" || true

if (( have_librechat )); then
    echo "== Stopping LibreChat if running =="
    compose down || echo "WARNING: LibreChat was not stopped (see the message above)." >&2
fi

echo "== Starting llama-server =="
bash "$ROOT/scripts/start_qwen.sh"

if (( have_librechat )); then
    echo "== Starting LibreChat =="
    prepare_librechat "$LC_DIR" "$(cat "$ROOT/.qwen_port")"
    compose up -d
    echo ""
    echo "== LibreChat should be reachable at http://localhost:3080 =="
fi
echo "   llama-server on port: $(cat "$ROOT/.qwen_port")"
