"""scripts/stop_suite.ps1 and a pid file whose number now belongs to another program.

Windows reuses process numbers soon. A pid file left behind by a crash or a reboot can name
a program that has nothing to do with the suite, and the stop script used to end it
(found next to #80, where stop_qwen.ps1 had the same fault). Each pid file now names the
program it expects; anything else is left running and the stale file is removed.

Runs a throw-away copy of scripts/ with free ports and no compose files, so the only
processes it can touch are the ones this test starts. Windows only.
"""
from __future__ import annotations

import os
import shutil
import socket
import subprocess
import sys

import pytest

from conftest import REPO

POWERSHELL = shutil.which("powershell")
PING = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32", "PING.EXE")

pytestmark = pytest.mark.skipif(
    sys.platform != "win32" or POWERSHELL is None or not os.path.exists(PING),
    reason="Windows PowerShell and PING.EXE needed",
)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def start(exe, *args):
    """A harmless long-running process (PING, possibly copied under another name)."""
    return subprocess.Popen([str(exe), *args, "-n", "120", "127.0.0.1"],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def alive(proc):
    return proc.poll() is None


@pytest.fixture
def suite(tmp_path):
    root = tmp_path / "suite with space"
    shutil.copytree(REPO / "scripts", root / "scripts",
                    ignore=shutil.ignore_patterns(".suite", "tests", "__pycache__", "live"))
    (root / "scripts" / ".suite").mkdir()
    (root / "Qwen3.6").mkdir()
    procs = []
    yield root, tmp_path, procs
    for p in procs:
        if alive(p):
            p.kill()
            p.wait(10)


def run_stop(root):
    ports = ["-PhoenixPort", str(free_port()), "-SpeakPort", str(free_port()),
             "-SpeechMcpPort", str(free_port()), "-LibrechatPort", str(free_port()),
             "-QwenPort", str(free_port())]
    return subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                           "-File", str(root / "scripts" / "stop_suite.ps1"), *ports],
                          capture_output=True, text=True, timeout=180)


def test_a_reused_number_in_every_pid_file_is_left_running(suite):
    root, _tmp, procs = suite
    other = start(PING)
    procs.append(other)
    files = [root / "Qwen3.6" / ".qwen_pid"] + [
        root / "scripts" / ".suite" / f
        for f in ("phoenix.pid", "qwen.pid", "speech_http.pid", "speech_mcp.pid", "claudespeak.pid")
    ]
    for f in files:
        f.write_text(str(other.pid))

    r = run_stop(root)

    assert alive(other), "stop_suite.ps1 ended a program that only happened to have a recorded number\n" + r.stdout
    assert r.returncode == 0, r.stdout + r.stderr
    assert "not llama-server: left running" in r.stdout, r.stdout
    assert not [f.name for f in files if f.exists()], "stale pid files were kept"


def test_the_programs_the_suite_started_are_still_stopped(suite):
    root, tmp_path, procs = suite
    server = tmp_path / "llama-server.exe"
    shutil.copy(PING, server)
    llama = start(server)
    helper = subprocess.Popen(["cmd", "/c", PING, "-n", "120", "127.0.0.1"],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    procs += [llama, helper]
    (root / "Qwen3.6" / ".qwen_pid").write_text(str(llama.pid))
    (root / "scripts" / ".suite" / "phoenix.pid").write_text(str(helper.pid))

    r = run_stop(root)

    assert r.returncode == 0, r.stdout + r.stderr
    assert llama.wait(15) is not None and helper.wait(15) is not None
    assert "stopped Qwen llama-server" in r.stdout and "stopped Phoenix helper" in r.stdout, r.stdout
