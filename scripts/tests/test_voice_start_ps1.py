"""ClaudeSpeak/claude-voice-connector-http/start.ps1 runs under Windows PowerShell 5.1.

The script is run for real with `python` replaced by a fake function, so no
server is started. CI on Linux has only `pwsh`, which accepts syntax that 5.1
does not, so the parse check also rejects the newer operators. Every test runs
under each PowerShell that is installed (`powershell` 5.1 and/or `pwsh` 7).

The last test starts the real server through the script and asks it for
/healthz (#46); it runs where the server's Python packages are installed.
"""
from __future__ import annotations

import os
import queue
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.request

import pytest

from conftest import REPO

# Windows PowerShell 5.1 is the script's target; CI on Linux has `pwsh`.
SHELLS = [s for s in (shutil.which("powershell"), shutil.which("pwsh")) if s]

pytestmark = pytest.mark.skipif(not SHELLS, reason="PowerShell not available")

SCRIPT = REPO / "ClaudeSpeak" / "claude-voice-connector-http" / "start.ps1"

PARSE = r"""
param([string]$Script)
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$tokens, [ref]$errors)
$errors | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" }
# 5.1 reports the lines above. PowerShell 7 parses these without complaint.
$ast.FindAll({
    param($node)
    $node.GetType().Name -in 'TernaryExpressionAst', 'PipelineChainAst' -or
    "$($node.Operator)" -like 'QuestionQuestion*' -or
    $node.NullConditional
  }, $true) | ForEach-Object { "line $($_.Extent.StartLineNumber): needs PowerShell 7: $($_.Extent.Text)" }
"""

RUN = r"""
function python {
  "server: $args"
  "env: host=$env:CLAUDE_SPEAK_HOST port=$env:CLAUDE_SPEAK_PORT"
}
& '@SCRIPT@' @ARGS@
"""


@pytest.fixture(params=SHELLS, ids=[os.path.basename(s) for s in SHELLS])
def shell(request):
    return request.param


def powershell(shell, tmp_path, source, *args, env=None):
    harness = tmp_path / "harness.ps1"
    harness.write_text(source)
    r = subprocess.run(
        [shell, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(harness), *args],
        capture_output=True, text=True, timeout=120, env=env,
    )
    assert r.returncode == 0, r.stdout + r.stderr
    return r.stdout.splitlines(), r.stderr


def test_parses_without_newer_powershell_syntax(shell, tmp_path):
    lines, stderr = powershell(shell, tmp_path, PARSE, "-Script", str(SCRIPT))
    assert lines == [] and stderr == "", "\n".join(lines) + stderr


@pytest.mark.parametrize(
    "overrides, args, shown, host, port",
    [
        ({}, "", "127.0.0.1:7712", "", ""),
        ({"CLAUDE_SPEAK_HOST": "0.0.0.0", "CLAUDE_SPEAK_PORT": "9001"}, "",
         "0.0.0.0:9001", "0.0.0.0", "9001"),
        ({"CLAUDE_SPEAK_HOST": "0.0.0.0", "CLAUDE_SPEAK_PORT": "9001"},
         "-BindHost 10.0.0.1 -Port 9002", "10.0.0.1:9002", "10.0.0.1", "9002"),
    ],
    ids=["defaults", "environment", "parameters"],
)
def test_reaches_the_server_with_host_and_port(shell, tmp_path, overrides, args, shown, host, port):
    # A copy, so that no sibling venv is picked up in place of the fake.
    script = tmp_path / "suite with space" / "http" / "start.ps1"
    script.parent.mkdir(parents=True)
    shutil.copy(SCRIPT, script)
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("CLAUDE_SPEAK_")}
    env.update(overrides)

    lines, stderr = powershell(
        shell, tmp_path, RUN.replace("@SCRIPT@", str(script)).replace("@ARGS@", args), env=env
    )

    assert f"Starting ClaudeSpeak HTTP TTS on {shown}" in lines, lines + [stderr]
    assert any(l.startswith("server: ") and l.endswith("server.py") for l in lines), lines
    assert f"env: host={host} port={port}" in lines, lines


def server_python():
    """The interpreter start.ps1 picks: the sibling venv, else `python` on PATH."""
    venv = SCRIPT.parents[1] / "claude-voice-connector-stdio" / ".venv"
    for candidate in (venv / "Scripts" / "python.exe", venv / "bin" / "python"):
        if candidate.exists():
            return str(candidate)
    return shutil.which("python")


def can_serve(python):
    if not python:
        return False
    r = subprocess.run([python, "-c", "import fastapi, uvicorn, pydantic, yaml"], capture_output=True)
    return r.returncode == 0


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def stop_tree(proc):
    """Stop the shell this test started and everything it started (nothing else)."""
    if sys.platform == "win32":
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True)
    else:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    proc.wait(timeout=30)


@pytest.mark.skipif(not can_serve(server_python()), reason="the voice server's packages are not installed")
def test_starts_the_real_server_with_port_and_bindhost(shell, tmp_path):
    port = free_port()
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith("CLAUDE_SPEAK_")}
    env.update(PYTHONDONTWRITEBYTECODE="1", PYTHONUNBUFFERED="1")
    proc = subprocess.Popen(
        [shell, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
         "-File", str(SCRIPT), "-Port", str(port), "-BindHost", "127.0.0.1"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env,
        start_new_session=sys.platform != "win32",
    )
    lines: queue.Queue = queue.Queue()
    threading.Thread(target=lambda: [lines.put(l.rstrip()) for l in proc.stdout] + [lines.put(None)],
                     daemon=True).start()
    seen = []
    try:
        # Event-driven: wait for uvicorn's own "running" line, then ask the server.
        deadline = time.monotonic() + 90
        while True:
            line = lines.get(timeout=max(0.1, deadline - time.monotonic()))
            assert line is not None, "start.ps1 exited before the server ran:\n" + "\n".join(seen)
            seen.append(line)
            if f"Uvicorn running on http://127.0.0.1:{port}" in line:
                break
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=10) as r:
            assert r.status == 200
            assert b'"ok":true' in r.read()
        assert f"Starting ClaudeSpeak HTTP TTS on 127.0.0.1:{port}" in seen, seen
    finally:
        stop_tree(proc)
