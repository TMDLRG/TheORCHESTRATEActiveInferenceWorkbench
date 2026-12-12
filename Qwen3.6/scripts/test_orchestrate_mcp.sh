#!/usr/bin/env bash
# Smoke-tests an MCP server over SSE: initialize AND tools/list must echo their
# request ids with a result (#182; the old version only checked `initialize`,
# had a CRLF-only SSE parser and no connect timeout).
#
# Exit codes: 0 PASS, 2 the server answered incorrectly, 1 could not connect /
# timed out / bad setup.
#
# Default target is the shipped voice MCP (127.0.0.1:7711/sse, expecting the
# `speak` tool). For the orchestrate MCP run it from the LibreChat container's
# network, e.g.:
#   MCP_HOST=host.docker.internal MCP_PORT=9001 MCP_KEY=... ./test_orchestrate_mcp.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v node >/dev/null 2>&1; then
    echo "node is required" >&2
    exit 1
fi

: "${MCP_HOST:=127.0.0.1}" "${MCP_PORT:=7711}" "${MCP_PATH:=/sse}"
export MCP_HOST MCP_PORT MCP_PATH
[[ -n "${VOICE_API_TOKEN:-}" && -z "${MCP_KEY:-}" ]] && export MCP_KEY="$VOICE_API_TOKEN"

exec node "$HERE/mcp_smoke.mjs" "$@"
