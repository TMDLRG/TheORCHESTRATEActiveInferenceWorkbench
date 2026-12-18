"""What start_suite.sh / start_suite.ps1 do when the chat stack cannot start, or when the voice
service is down while LibreChat is up (#180).

A throw-away copy of the launcher runs with fake `docker`, `mix` and `python`/`python3`; the bash
launcher also gets a fake `curl` whose answers follow the fake stack's state. The PowerShell
launcher probes with .NET, so there the test serves the LibreChat and voice ports itself. Every
port is a random free one; nothing outside the test is started or stopped.
"""
from __future__ import annotations

import http.server
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
from pathlib import Path

import pytest

from conftest import BASH, REPO, needs_bash

pytestmark = needs_bash

POWERSHELL = shutil.which("powershell")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def script(path, body):
    path.write_text("#!/usr/bin/env bash\n" + body, newline="\n")
    path.chmod(0o755)


# The stack as Compose would run it: `up -d` starts everything, `up -d voice` the voice
# service. FAKE_DOCKER=up-fails / voice-fails make those fail as a missing build context does.
FAKE_DOCKER = r"""
echo "$*" >> "$SUITE_TEST_DIR/docker.log"
case " $* " in
  *" up -d voice "*)
    if [[ "${FAKE_DOCKER:-}" == voice-fails ]]; then
      echo 'unable to prepare context: path "/x/ClaudeSpeak" not found' >&2; exit 1
    fi
    touch "$SUITE_TEST_DIR/voice.up" ;;
  *" up -d "*)
    if [[ "${FAKE_DOCKER:-}" == up-fails ]]; then
      echo 'unable to prepare context: path "/x/ClaudeSpeak" not found' >&2; exit 1
    fi
    touch "$SUITE_TEST_DIR/librechat.up" "$SUITE_TEST_DIR/voice.up" ;;
esac
exit 0
"""


def make_tree(tmp_path):
    root = tmp_path / "suite with space"
    shutil.copytree(REPO / "scripts", root / "scripts",
                    ignore=shutil.ignore_patterns(".suite", "tests", "__pycache__", "live"))
    (root / "active_inference").mkdir()
    lc = root / "Qwen3.6" / "librechat"
    lc.mkdir(parents=True)
    (lc / "docker-compose.yml").write_text("services: {}")
    (root / "Qwen3.6" / "compose.librechat-workshop.yml").write_text("services: {}")
    shutil.copy(REPO / "Qwen3.6" / "librechat.yaml.template", root / "Qwen3.6")
    (lc / "data-node").mkdir()
    (lc / "data-node" / "keep").write_text("")  # an installation that has run before
    bin_ = tmp_path / "bin"
    bin_.mkdir()
    script(bin_ / "docker", FAKE_DOCKER)
    return root, bin_


def ports():
    return {name: str(free_port()) for name in
            ("PHOENIX_PORT", "SPEAK_PORT", "SPEECH_MCP_PORT", "QWEN_PORT", "LIBRECHAT_PORT")}


def banner(out):
    """(lines listed as live, lines listed as NOT running) of the launcher's closing list."""
    tail = out.split("is live.", 1)[1]
    live, _, down = tail.partition("NOT running")
    return live, down


# ------------------------------------------------------------------ bash launcher


@pytest.fixture
def sh_suite(tmp_path):
    root, bin_ = make_tree(tmp_path)
    # `mix phx.server`: record our own pid, then become the long-running server.
    script(bin_ / "mix", 'echo $$ > "$SUITE_TEST_DIR/mix.pid"\nexec sleep 120\n')
    script(bin_ / "python3", "exit 1\n")  # the seeders fail at once
    script(bin_ / "curl",
           'for a in "$@"; do url="$a"; done\n'
           'up() { [[ -e "$SUITE_TEST_DIR/$1" ]] && printf 200 || printf 000; }\n'
           'case "$url" in\n'
           '  *":$PHOENIX_PORT/"*) [[ -s "$SUITE_TEST_DIR/mix.pid" ]] && printf 200 || printf 000 ;;\n'
           '  *":$LIBRECHAT_PORT/"*) up librechat.up ;;\n'
           '  *":$SPEAK_PORT/"*|*":$SPEECH_MCP_PORT/"*) up voice.up ;;\n'
           '  *) printf 000 ;;\n'
           'esac\n')
    env = {**os.environ, **ports(), "PATH": f"{bin_}{os.pathsep}{os.environ['PATH']}",
           "SUITE_TEST_DIR": tmp_path.as_posix(), "SUITE_POLL_SECONDS": "1", "SUITE_PROBE_TIMEOUT": "1"}
    env.pop("VOICE_API_TOKEN", None)
    yield root, tmp_path, env
    pid_file = tmp_path / "mix.pid"
    if pid_file.exists():
        subprocess.run([BASH, "-c", f"kill -9 {pid_file.read_text().strip()} 2>/dev/null || true"])


def run_sh(root, tmp, env, **extra):
    # Output goes to a file: the fake Phoenix must not hold the test's pipes open.
    with open(tmp / "start.log", "w") as log:
        r = subprocess.run([BASH, str(root / "scripts" / "start_suite.sh")], env={**env, **extra},
                           stdout=log, stderr=log, timeout=120)
    out = re.sub(r"\x1b\[[0-9;]*m", "", (tmp / "start.log").read_text(encoding="utf-8", errors="replace"))
    docker = (tmp / "docker.log").read_text() if (tmp / "docker.log").exists() else ""
    return r.returncode, out, docker


def test_sh_goes_on_to_phoenix_when_compose_up_fails(sh_suite):
    root, tmp, env = sh_suite
    code, out, _ = run_sh(root, tmp, env, FAKE_DOCKER="up-fails")
    assert code == 0, out
    assert "docker compose up failed" in out and "ClaudeSpeak" in out, out  # what failed, and why
    assert "suite with space/scripts/.suite/logs/librechat.log" in out, "says where the log is"  # (Git Bash: /tmp/...)
    assert (tmp / "mix.pid").exists(), "Phoenix was not started:\n" + out
    live, down = banner(out)
    for name in ("Full chat", "Speech TTS", "Speech MCP", "Qwen API"):
        assert name not in live and name in down, out
    assert "Workbench" in live


def test_sh_starts_a_voice_service_that_is_down_while_librechat_is_up(sh_suite):
    root, tmp, env = sh_suite
    (tmp / "librechat.up").touch()
    code, out, docker = run_sh(root, tmp, env)
    assert code == 0, out
    assert "LibreChat is up, but the voice service is not" in out, out
    assert re.search(r"(^| )up -d voice$", docker, re.M), docker
    assert "Speech HTTP (voice container) ready" in out and "Speech MCP  (voice container) ready" in out, out
    live, down = banner(out)
    assert "Speech TTS" in live and "Speech MCP" in live and "Full chat" in live, out
    assert "Speech" not in down


def test_sh_never_lists_a_voice_service_that_could_not_be_started(sh_suite):
    root, tmp, env = sh_suite
    (tmp / "librechat.up").touch()
    code, out, docker = run_sh(root, tmp, env, FAKE_DOCKER="voice-fails")
    assert code == 0, out
    assert "up -d voice" in docker
    assert "docker compose up failed: the voice service did not start" in out and "ClaudeSpeak" in out, out
    assert (tmp / "mix.pid").exists()
    live, down = banner(out)
    assert "Full chat" in live
    for name in ("Speech TTS", "Speech MCP"):
        assert name not in live and name in down, out


def test_sh_leaves_a_running_voice_service_alone(sh_suite):
    root, tmp, env = sh_suite
    (tmp / "librechat.up").touch()
    (tmp / "voice.up").touch()
    code, out, docker = run_sh(root, tmp, env)
    assert code == 0 and "voice service already running" in out, out
    assert "up -d" not in docker
    assert "NOT running" in out and "Speech" not in banner(out)[1]  # only Qwen is missing here


# ------------------------------------------------------------------ PowerShell launcher


class Stack(http.server.BaseHTTPRequestHandler):
    """LibreChat or voice: 200 while the fake stack says it is up, else 503."""

    def do_GET(self):
        up = (Path(self.server.state_dir) / self.server.state_file).exists()
        self.send_response(200 if up else 503)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *a):
        pass


@pytest.fixture
def ps_suite(tmp_path):
    root, bin_ = make_tree(tmp_path)
    shutil.copy(REPO / "scripts" / "start_suite.ps1", root / "scripts")
    (bin_ / "docker.cmd").write_text(f'@"{BASH}" "%~dp0docker" %*\r\n')
    # `mix phx.server` (run through cmd /c): a plain HTTP server on %PORT%.
    (bin_ / "mix.cmd").write_text(f'@"{sys.executable}" -m http.server %PORT% --bind 127.0.0.1\r\n')
    (bin_ / "python.cmd").write_text("@exit /b 1\r\n")  # the seeders fail at once
    p = ports()
    servers = []
    for port, state in ((p["LIBRECHAT_PORT"], "librechat.up"), (p["SPEAK_PORT"], "voice.up"),
                        (p["SPEECH_MCP_PORT"], "voice.up")):
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", int(port)), Stack)
        srv.state_dir, srv.state_file = tmp_path, state
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        servers.append(srv)
    env = {**os.environ, "PATH": f"{bin_}{os.pathsep}{os.environ['PATH']}", "SUITE_TEST_DIR": tmp_path.as_posix()}
    env.pop("VOICE_API_TOKEN", None)
    yield root, tmp_path, env, p
    for srv in servers:
        srv.shutdown()
    pid_file = root / "scripts" / ".suite" / "phoenix.pid"
    if pid_file.exists():  # cmd.exe and the fake Phoenix it started
        subprocess.run(["taskkill", "/F", "/T", "/PID", pid_file.read_text(encoding="utf-16").strip()],
                       capture_output=True)


def run_ps(root, tmp, env, p, **extra):
    args = ["-NoBrowser", "-PhoenixPort", p["PHOENIX_PORT"], "-SpeakPort", p["SPEAK_PORT"],
            "-SpeechMcpPort", p["SPEECH_MCP_PORT"], "-LibrechatPort", p["LIBRECHAT_PORT"], "-QwenPort", p["QWEN_PORT"]]
    with open(tmp / "start.log", "w") as log:
        r = subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                            str(root / "scripts" / "start_suite.ps1"), *args],
                           env={**env, **extra}, stdout=log, stderr=log, timeout=240)
    out = (tmp / "start.log").read_text(encoding="utf-8", errors="replace")
    docker = (tmp / "docker.log").read_text() if (tmp / "docker.log").exists() else ""
    return r.returncode, out, docker


windows_only = pytest.mark.skipif(sys.platform != "win32" or POWERSHELL is None,
                                  reason="start_suite.ps1 runs docker through cmd.exe")


@windows_only
def test_ps1_goes_on_to_phoenix_when_compose_up_fails(ps_suite):
    root, tmp, env, p = ps_suite
    code, out, _ = run_ps(root, tmp, env, p, FAKE_DOCKER="up-fails")
    assert code == 0, out
    assert "docker compose up failed (exit 1): the chat and voice stack did not start" in out, out
    assert "ClaudeSpeak" in out and str(root / "scripts" / ".suite" / "logs" / "librechat.log") in out, out
    assert f"Phoenix ready at http://127.0.0.1:{p['PHOENIX_PORT']}/" in out, out
    live, down = banner(out)
    for name in ("Full chat", "Speech TTS", "Speech MCP", "Qwen API"):
        assert name not in live and name in down, out


@windows_only
def test_ps1_starts_a_voice_service_that_is_down_while_librechat_is_up(ps_suite):
    root, tmp, env, p = ps_suite
    (tmp / "librechat.up").touch()
    code, out, docker = run_ps(root, tmp, env, p)
    assert code == 0, out
    assert "LibreChat is up, but the voice service is not" in out, out
    assert re.search(r"(^| )up -d voice\s*$", docker, re.M), docker
    assert "Speech HTTP (voice) ready" in out and "Speech MCP  (voice) ready" in out, out
    live, down = banner(out)
    assert "Speech TTS" in live and "Speech MCP" in live and "Full chat" in live, out
    assert "Speech" not in down


@windows_only
def test_ps1_never_lists_a_voice_service_that_could_not_be_started(ps_suite):
    root, tmp, env, p = ps_suite
    (tmp / "librechat.up").touch()
    code, out, docker = run_ps(root, tmp, env, p, FAKE_DOCKER="voice-fails")
    assert code == 0, out
    assert "up -d voice" in docker, docker
    assert "docker compose up failed (exit 1): the voice service did not start" in out, out
    live, down = banner(out)
    assert "Full chat" in live
    for name in ("Speech TTS", "Speech MCP"):
        assert name not in live and name in down, out


@windows_only
def test_ps1_starts_qwen_on_the_port_it_was_given(tmp_path):
    """-QwenPort was only probed: start_qwen.ps1 was not told it and began at 8090
    (start_suite.sh passes it as START_PORT) (#180)."""
    root = tmp_path / "suite with space"
    (root / "scripts").mkdir(parents=True)
    shutil.copy(REPO / "scripts" / "start_suite.ps1", root / "scripts")
    shutil.copytree(REPO / "scripts" / "lib", root / "scripts" / "lib")
    (root / "Qwen3.6" / "scripts").mkdir(parents=True)
    # Records where it was told to start, then fails like a server that could not load.
    (root / "Qwen3.6" / "scripts" / "start_qwen.ps1").write_text(
        'param([int]$StartPort = 8090)\n'
        'Set-Content (Join-Path (Split-Path -Parent $PSScriptRoot) ".qwen_port") $StartPort -NoNewline\n'
        'exit 1\n')
    port = free_port()
    r = subprocess.run([POWERSHELL, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                        str(root / "scripts" / "start_suite.ps1"), "-NoBrowser", "-QwenPort", str(port)],
                       env={**os.environ, "SUITE_STOP_AFTER": "qwen"}, capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stdout + r.stderr
    assert (root / "Qwen3.6" / ".qwen_port").read_text() == str(port), r.stdout
