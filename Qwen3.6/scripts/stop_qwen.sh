#!/usr/bin/env bash
# Stop the llama-server started by start_qwen.sh (uses the recorded PID only;
# pass --all to additionally sweep any process named llama-server).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Running, and not merely a dead process its parent has yet to reap (a zombie still
# answers `kill -0`).
is_alive() {
    kill -0 "$1" 2>/dev/null && [[ "$(ps -o stat= -p "$1" 2>/dev/null)" != Z* ]]
}

# Kill a PID that start_qwen.sh recorded; fails when it is still there afterwards. Under Git Bash/MSYS `$!` is an MSYS
# pid, so translate it to the Windows pid before calling taskkill.
kill_pid() {
    local pid="$1" winpid=""
    [[ -r "/proc/$pid/winpid" ]] && winpid="$(cat "/proc/$pid/winpid")"
    if [[ -n "$winpid" ]] && command -v taskkill >/dev/null 2>&1; then
        taskkill //F //PID "$winpid" >/dev/null 2>&1 || true
    fi
    if is_alive "$pid"; then
        kill "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            is_alive "$pid" || return 0
            sleep 1
        done
        kill -9 "$pid" 2>/dev/null || true
        sleep 1
        ! is_alive "$pid"
    fi
}

if [[ -f .qwen_pid ]]; then
    target="$(cat .qwen_pid)"
    echo "Stopping llama-server PID $target"
    # The pid file stays while the process does, so that a failed stop can be retried.
    if [[ "$target" =~ ^[0-9]+$ ]] && ! kill_pid "$target"; then
        echo "FAILED to stop llama-server PID $target" >&2
        exit 1
    fi
    rm -f .qwen_pid
fi

if [[ "${1:-}" == "--all" ]]; then
    if command -v pkill >/dev/null 2>&1; then
        pkill -x llama-server 2>/dev/null || true
    elif command -v taskkill >/dev/null 2>&1; then
        taskkill //F //IM llama-server.exe >/dev/null 2>&1 || true
    fi
fi
rm -f .qwen_port
echo "Stopped."
