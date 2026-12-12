"""Behavioural tests for the launcher scripts, using fake binaries (#48 #80)."""
from __future__ import annotations

import http.server
import os
import shutil
import socket
import stat
import sys
import textwrap
import threading
import time
from pathlib import Path

import pytest

from conftest import REPO, needs_bash, run_bash

pytestmark = needs_bash

FAKE_SERVER = textwrap.dedent(
    """\
    #!/usr/bin/env python3
    # Fake llama-server: records argv, serves /v1/models on --port.
    import http.server, sys, json
    args = sys.argv[1:]
    open("fake_args.json", "w").write(json.dumps(args))
    port = int(args[args.index("--port") + 1])
    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
        def log_message(self, *a): pass
    http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
    """
)

FAKE_DEAD = "#!/usr/bin/env bash\necho 'boom' >&2\nexit 3\n"


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@pytest.fixture
def qwen(tmp_path):
    """A throw-away copy of Qwen3.6/scripts with a fake model + binary."""
    root = tmp_path / "Qwen3.6 with space"
    shutil.copytree(REPO / "Qwen3.6" / "scripts", root / "scripts")
    (root / "models").mkdir()
    (root / "models" / "Qwen3.6-35B-A3B-Q8_0.gguf").write_bytes(b"x")
    (root / "llama.cpp-bin").mkdir()
    return root


def install(qwen, body):
    exe = qwen / "llama.cpp-bin" / "llama-server"
    # Use the interpreter running the tests so the fake works on every OS.
    exe.write_text(body.replace("#!/usr/bin/env python3", f"#!{Path(sys.executable).as_posix()}"), newline="\n")
    exe.chmod(exe.stat().st_mode | stat.S_IEXEC)
    return exe


def test_start_qwen_runs_on_posix_layout_binds_loopback_and_stops(qwen):
    install(qwen, FAKE_SERVER)
    port = free_port()
    env = {"START_PORT": str(port), "QWEN_START_TIMEOUT": "30", "QWEN_POLL_SECONDS": "0.2",
           "QWEN_API_KEY": "k3y"}
    r = run_bash([str(qwen / "scripts" / "start_qwen.sh")], env=env)
    try:
        assert r.returncode == 0, r.stdout + r.stderr
        import json

        args = json.loads((qwen / "fake_args.json").read_text())
        assert args[args.index("--host") + 1] == "127.0.0.1"  # not 0.0.0.0 (#22)
        assert args[args.index("--api-key") + 1] == "k3y"
        assert (qwen / ".qwen_pid").exists()
    finally:
        s = run_bash([str(qwen / "scripts" / "stop_qwen.sh")])
    assert s.returncode == 0
    assert not (qwen / ".qwen_pid").exists() and not (qwen / ".qwen_port").exists()
    # the recorded pid was the real server: nothing listens any more
    deadline = time.time() + 10
    while time.time() < deadline:
        with socket.socket() as sock:
            if sock.connect_ex(("127.0.0.1", port)) != 0:
                return
        time.sleep(0.2)
    pytest.fail("llama-server survived stop_qwen.sh")


def test_start_qwen_fails_fast_when_the_server_dies(qwen):
    install(qwen, FAKE_DEAD)
    start = time.time()
    r = run_bash([str(qwen / "scripts" / "start_qwen.sh")],
                 env={"START_PORT": str(free_port()), "QWEN_START_TIMEOUT": "120", "QWEN_POLL_SECONDS": "0.2"})
    assert r.returncode != 0
    assert time.time() - start < 30, "must not wait out the 120s timeout for a dead child"
    assert "exited before becoming healthy" in r.stdout


def test_start_qwen_reports_missing_binary_without_windows_assumptions(qwen):
    r = run_bash([str(qwen / "scripts" / "start_qwen.sh")], env={"PATH": os.environ["PATH"]})
    assert r.returncode == 1
    assert "llama-server" in r.stdout and "powershell" not in (r.stdout + r.stderr).lower()


def test_download_model_script_handles_both_venv_layouts():
    text = (REPO / "Qwen3.6/scripts/download_model.sh").read_text()
    assert "venv/bin/activate" in text and "venv/Scripts/activate" in text


def test_test_qwen_api_exits_nonzero_against_a_dead_port(qwen):
    (qwen / "scripts" / "test_qwen_api.sh").chmod(0o755)
    r = run_bash([str(qwen / "scripts" / "test_qwen_api.sh")],
                 env={"HOST": f"http://127.0.0.1:{free_port()}"}, timeout=120)
    assert r.returncode != 0


def test_restart_all_uses_the_workshop_overlay():
    text = (REPO / "Qwen3.6/scripts/restart_all.sh").read_text()
    assert "compose.librechat-workshop.yml" in text
    assert "docker-compose.yml" in text and "-f" in text


# ---------------------------------------------------------------- readiness probe (#48)


class SSEHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        try:
            self.wfile.write(b"event: endpoint\ndata: /messages/\n\n")
            self.wfile.flush()
            time.sleep(6)  # hold the stream open like a real SSE endpoint
        except Exception:
            pass

    def log_message(self, *a):
        pass


def test_up_http_reports_200_for_a_held_open_sse_stream():
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), SSEHandler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        url = f"http://127.0.0.1:{srv.server_port}/sse"
        r = run_bash(["-c", f'source "{(REPO / "scripts/lib/suite_common.sh").as_posix()}"; up_http {url} 1'])
        assert r.stdout.strip() == "200", r.stdout + r.stderr  # was "200000"
    finally:
        srv.shutdown()


def test_up_http_reports_000_for_a_closed_port():
    r = run_bash(["-c", f'source "{(REPO / "scripts/lib/suite_common.sh").as_posix()}"; '
                        f'up_http http://127.0.0.1:{free_port()}/ 1'])
    assert r.stdout.strip() == "000"


def test_wait_until_up_fails_fast_when_the_watched_process_is_dead():
    lib = (REPO / "scripts/lib/suite_common.sh").as_posix()
    cmd = (f'source "{lib}"; (exit 1) & p=$!; wait $p 2>/dev/null; '
           f'SUITE_POLL_SECONDS=1 wait_until_up X http://127.0.0.1:{free_port()}/ 100 200 $p')
    start = time.time()
    r = run_bash(["-c", cmd])
    assert r.returncode == 1 and time.time() - start < 20


def test_stop_suite_does_not_sweep_all_beam_processes_by_default():
    text = (REPO / "scripts/stop_suite.sh").read_text()
    assert "--sweep-beam" in text
    assert "stop_qwen.sh" in text
