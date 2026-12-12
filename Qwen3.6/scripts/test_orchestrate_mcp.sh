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

# Git Bash/MSYS rewrites env values that look like POSIX paths ("/sse" ->
# "C:/Program Files/Git/sse") for native programs such as node.exe: switch that off
# and leave MCP_PATH unset unless the caller wants another path (node defaults to /sse).
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
: "${MCP_HOST:=127.0.0.1}" "${MCP_PORT:=7711}"
export MCP_HOST MCP_PORT
[[ -n "${VOICE_API_TOKEN:-}" && -z "${MCP_KEY:-}" ]] && export MCP_KEY="$VOICE_API_TOKEN"

SMOKE="$HERE/mcp_smoke.mjs"
command -v cygpath >/dev/null 2>&1 && SMOKE="$(cygpath -m "$SMOKE")"  # native node needs a Windows path
exec node "$SMOKE" "$@"
