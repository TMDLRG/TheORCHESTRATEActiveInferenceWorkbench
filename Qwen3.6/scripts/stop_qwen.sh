#!/usr/bin/env bash
# Stop the llama-server started by start_qwen.sh (uses the recorded PID only;
# pass --all to additionally sweep any process named llama-server).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Kill a PID that start_qwen.sh recorded. Under Git Bash/MSYS `$!` is an MSYS
# pid, so translate it to the Windows pid before calling taskkill.
kill_pid() {
    local pid="$1" winpid=""
    [[ -r "/proc/$pid/winpid" ]] && winpid="$(cat "/proc/$pid/winpid")"
    if [[ -n "$winpid" ]] && command -v taskkill >/dev/null 2>&1; then
        taskkill //F //PID "$winpid" >/dev/null 2>&1 || true
    fi
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            kill -0 "$pid" 2>/dev/null || return 0
            sleep 1
        done
        kill -9 "$pid" 2>/dev/null || true
    fi
}

if [[ -f .qwen_pid ]]; then
    target="$(cat .qwen_pid)"
    echo "Stopping llama-server PID $target"
    [[ "$target" =~ ^[0-9]+$ ]] && kill_pid "$target"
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
