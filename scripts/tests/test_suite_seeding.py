"""What the launchers say when LibreChat could not be seeded completely."""
from __future__ import annotations

import http.server
import os
import shutil
import subprocess
import sys
import threading

import pytest

from conftest import REPO, needs_bash, run_bash

SAID = "[seed] CHAPTER SEARCH IS MISSING for: ch01, ch02"


class Up(http.server.BaseHTTPRequestHandler):
    """Every service of the suite, already running."""

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *a):
        pass


def launch(tmp_path, shell, seeder):
    root = tmp_path / "repo"
    shutil.copytree(REPO / "scripts", root / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__", ".suite"))
    (root / "scripts" / "librechat_bootstrap.py").write_text("")
    (root / "tools" / "librechat_seed").mkdir(parents=True)
    (root / "tools" / "librechat_seed" / "seed.py").write_text(seeder)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Up)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    port = str(srv.server_port)
    env = {**os.environ, "VOICE_API_TOKEN": "t", "QWEN_API_KEY": ""}
    try:
        if shell == "bash":
            shim = tmp_path / "bin"
            shim.mkdir()
            (shim / "python3").write_text(f'#!/usr/bin/env bash\nexec "{sys.executable.replace(os.sep, "/")}" "$@"\n', newline="\n")
            (shim / "python3").chmod(0o755)
            env |= {name: port for name in ("PHOENIX_PORT", "SPEAK_PORT", "SPEECH_MCP_PORT", "LIBRECHAT_PORT", "QWEN_PORT")}
            env["PATH"] = str(shim) + os.pathsep + env["PATH"]
            r = run_bash([(root / "scripts" / "start_suite.sh").as_posix()], env=env, timeout=90,
                         encoding="utf-8", errors="replace")
        else:
            r = subprocess.run(
                [shutil.which("powershell"), "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(root / "scripts" / "start_suite.ps1"),
                 "-PhoenixPort", port, "-SpeakPort", port, "-SpeechMcpPort", port, "-LibrechatPort", port, "-QwenPort", port, "-NoBrowser"],
                capture_output=True, text=True, errors="replace", timeout=120, env=env)
    finally:
        srv.shutdown()
    assert r.returncode == 0, r.stdout + r.stderr
    return r.stdout


shells = pytest.mark.parametrize("shell", [
    pytest.param("bash", marks=needs_bash),
    pytest.param("powershell", marks=pytest.mark.skipif(sys.platform != "win32", reason="Windows launcher")),
])


@shells
def test_the_launcher_shows_what_the_seeder_could_not_set_up(tmp_path, shell):
    out = launch(tmp_path, shell, f"import sys; print('[files] noise'); print({SAID!r}); sys.exit(1)")
    assert "seed.py failed" in out and SAID in out, out
    assert "noise" not in out
    assert "is live" in out, "the suite itself still starts"


@shells
def test_the_launcher_adds_nothing_when_seeding_worked(tmp_path, shell):
    out = launch(tmp_path, shell, "print('[seed] not for the console')")
    assert "seed.py failed" not in out and "not for the console" not in out
