"""start_suite.sh -> stop_suite.sh against real processes (#328).

Runs a throw-away copy of scripts/ with a fake `mix`. Every port is a random free
one and `powershell`/`docker` are stubbed, so nothing outside the test is touched.
"""
from __future__ import annotations

import os
import shutil
import socket
import subprocess
import sys
import time

import pytest

from conftest import BASH, REPO, needs_bash, run_bash

pytestmark = needs_bash


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def script(path, body):
    path.write_text("#!/usr/bin/env bash\n" + body, newline="\n")
    path.chmod(0o755)


def alive(pid):
    return run_bash(["-c", f"kill -0 {pid} 2>/dev/null"]).returncode == 0


@pytest.fixture
def suite(tmp_path):
    root = tmp_path / "suite with space"
    shutil.copytree(REPO / "scripts", root / "scripts",
                    ignore=shutil.ignore_patterns(".suite", "tests", "__pycache__", "live"))
    (root / "active_inference").mkdir()
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    # `mix phx.server`: record our own pid, then become the long-running server.
    script(bin_ / "mix", 'echo $$ > "$SUITE_TEST_DIR/mix.pid"\nexec sleep 120\n')
    # curl: Phoenix answers 200 once the fake mix is up; everything else is down.
    script(bin_ / "curl",
           'for a in "$@"; do url="$a"; done\n'
           'if [[ "$url" == *":$PHOENIX_PORT/"* && -s "$SUITE_TEST_DIR/mix.pid" ]]; then printf 200; else printf 000; fi\n')
    for stub in ("powershell", "docker"):
        script(bin_ / stub, "exit 0\n")
    env = {
        "PATH": f"{bin_}{os.pathsep}{os.environ['PATH']}",
        "SUITE_TEST_DIR": tmp_path.as_posix(),
        "SUITE_POLL_SECONDS": "1",
        "SUITE_STOP_GRACE": "3",
        "PHOENIX_PORT": str(free_port()),
        "SPEAK_PORT": str(free_port()),
        "SPEECH_MCP_PORT": str(free_port()),
        "QWEN_PORT": str(free_port()),
        "LIBRECHAT_PORT": str(free_port()),
    }
    yield root, tmp_path, env
    pid_file = tmp_path / "mix.pid"
    if pid_file.exists():
        run_bash(["-c", f"kill -9 {pid_file.read_text().strip()} 2>/dev/null || true"])


def test_stop_suite_ends_the_real_phoenix_process(suite):
    root, tmp, env = suite
    # Output goes to a file: the fake server must not hold the test's pipes open.
    with open(tmp / "start.log", "w") as log:
        r = subprocess.run([BASH, str(root / "scripts" / "start_suite.sh")],
                           env={**os.environ, **env}, stdout=log, stderr=log, timeout=90)
    assert r.returncode == 0, (tmp / "start.log").read_text(errors="replace")
    mix_pid = (tmp / "mix.pid").read_text().strip()
    recorded = (root / "scripts" / ".suite" / "phoenix.pid").read_text().strip()
    assert recorded == mix_pid, "pid file must hold mix itself, not a wrapper subshell"
    assert alive(mix_pid)

    s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
    assert s.returncode == 0, s.stdout + s.stderr
    assert not alive(mix_pid), s.stdout
    assert not (root / "scripts" / ".suite" / "phoenix.pid").exists()


@pytest.mark.skipif(sys.platform == "win32" or not any(map(shutil.which, ("lsof", "ss", "fuser"))),
                    reason="POSIX port cleanup (Windows uses powershell)")
def test_stop_suite_frees_a_port_on_posix_without_a_pid_file(suite):
    root, tmp, env = suite
    # A real untracked listener on the Phoenix port, and no powershell stub result.
    server = subprocess.Popen([sys.executable, "-m", "http.server", env["PHOENIX_PORT"], "--bind", "127.0.0.1"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(100):
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1", int(env["PHOENIX_PORT"]))) == 0:
                    break
            time.sleep(0.1)
        os.remove(tmp / "bin" / "powershell")
        s = run_bash([str(root / "scripts" / "stop_suite.sh")], env=env)
        assert server.wait(timeout=10) is not None, s.stdout + s.stderr
    finally:
        if server.poll() is None:
            server.kill()
