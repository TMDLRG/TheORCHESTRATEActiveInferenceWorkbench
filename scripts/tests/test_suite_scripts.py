"""Behavioural tests for the launcher scripts, using fake binaries (#48 #80)."""
from __future__ import annotations

import http.server
import json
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
    if "--api-key-file" in args:
        open("fake_key", "w").write(open(args[args.index("--api-key-file") + 1]).read())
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
        assert "k3y" not in " ".join(args)  # never on the command line (#327)
        assert (qwen / "fake_key").read_text().strip() == "k3y"
        assert not (qwen / ".qwen_api_key").exists()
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


def test_start_qwen_builds_librechat_yaml_from_the_tracked_template_only(qwen):
    """librechat/ is an untracked LibreChat checkout. A stale template left there must not
    overwrite the config; the repository's own template (the one the launchers use) does."""
    install(qwen, FAKE_SERVER)
    shutil.copy(REPO / "Qwen3.6" / "librechat.yaml.template", qwen / "librechat.yaml.template")
    (qwen / "librechat").mkdir()
    (qwen / "librechat" / "librechat.yaml.template").write_text("STALE __PORT__\n", newline="\n")
    port = free_port()
    env = {"START_PORT": str(port), "QWEN_START_TIMEOUT": "30", "QWEN_POLL_SECONDS": "0.2",
           "QWEN_API_KEY": "k3y"}
    r = run_bash([str(qwen / "scripts" / "start_qwen.sh")], env=env)
    try:
        assert r.returncode == 0, r.stdout + r.stderr
        yaml_text = (qwen / "librechat" / "librechat.yaml").read_text()
        assert "STALE" not in yaml_text
        assert "__PORT__" not in yaml_text and f":{port}/v1" in yaml_text
        assert "${QWEN_API_KEY}" in yaml_text and "requiresOAuth: false" in yaml_text
    finally:
        run_bash([str(qwen / "scripts" / "stop_qwen.sh")])


def test_start_qwen_without_a_librechat_checkout_just_skips_the_config(qwen):
    install(qwen, FAKE_SERVER)
    shutil.copy(REPO / "Qwen3.6" / "librechat.yaml.template", qwen / "librechat.yaml.template")
    port = free_port()
    env = {"START_PORT": str(port), "QWEN_START_TIMEOUT": "30", "QWEN_POLL_SECONDS": "0.2"}
    r = run_bash([str(qwen / "scripts" / "start_qwen.sh")], env=env)
    try:
        assert r.returncode == 0, r.stdout + r.stderr
        assert not (qwen / "librechat").exists()
    finally:
        run_bash([str(qwen / "scripts" / "stop_qwen.sh")])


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


@pytest.mark.parametrize("layout", ["bin", "Scripts"])
def test_download_model_script_handles_both_venv_layouts(qwen, tmp_path, layout):
    """venv/bin on Linux and macOS, venv/Scripts on Windows; uv and hf are stubs (#80)."""
    (qwen / "venv" / layout).mkdir(parents=True)
    (qwen / "venv" / layout / "activate").write_text(f'echo "activated venv/{layout}"\n', newline="\n")
    stubs = tmp_path / "stubs"
    stubs.mkdir()
    for tool in ("uv", "hf"):
        (stubs / tool).write_text(f'#!/usr/bin/env bash\necho "{tool} $*"\n', newline="\n")
        (stubs / tool).chmod(0o755)
    r = run_bash([str(qwen / "scripts" / "download_model.sh")], env={"PATH": f"{stubs}{os.pathsep}{os.environ['PATH']}"})
    assert r.returncode == 0, r.stdout + r.stderr
    assert f"activated venv/{layout}" in r.stdout
    assert "hf download ggml-org/Qwen3.6-35B-A3B-GGUF Qwen3.6-35B-A3B-Q8_0.gguf" in r.stdout


def test_test_qwen_api_exits_nonzero_against_a_dead_port(qwen):
    (qwen / "scripts" / "test_qwen_api.sh").chmod(0o755)
    r = run_bash([str(qwen / "scripts" / "test_qwen_api.sh")],
                 env={"HOST": f"http://127.0.0.1:{free_port()}"}, timeout=120)
    assert r.returncode != 0


class FakeQwenAPI(http.server.BaseHTTPRequestHandler):
    """A llama-server API. `inverted`: reasoning on answers without reasoning and reasoning off
    with reasoning_content. `models_500`: GET /v1/models fails. Both are faults the smoke test
    must report (#80)."""
    inverted = False
    models_500 = False

    def _send(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.models_500:
            return self._send(500, {"error": "models broken"})
        self._send(200, {"object": "list", "data": [{"id": "Qwen3.6-35B-A3B-Q8_0", "object": "model"}]})

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        thinking = req["chat_template_kwargs"]["enable_thinking"] != self.inverted
        answer = "391" if "17 * 23" in req["messages"][0]["content"] else "Paris"
        msg = {"role": "assistant", "content": answer}
        if thinking:
            msg["reasoning_content"] = "17 * 23 = 340 + 51 = 391"
        self._send(200, {"object": "chat.completion", "choices": [{"index": 0, "message": msg, "finish_reason": "stop"}]})

    def log_message(self, *a):
        pass


def fake_qwen_api(**faults):
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), type("Q", (FakeQwenAPI,), faults))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


@pytest.mark.parametrize("faults, failing", [
    ({"inverted": True, "models_500": True}, ["GET /v1/models", "reasoning mode", "direct mode"]),
    ({"inverted": True}, ["reasoning mode", "direct mode"]),
    ({"models_500": True}, ["GET /v1/models"]),
], ids=["inverted-and-models-500", "inverted", "models-500"])
def test_test_qwen_api_fails_each_wrong_answer(qwen, faults, failing):
    """It read the whole log for reasoning_content, so a server with the reasoning modes
    swapped and a broken /v1/models passed (#80)."""
    srv = fake_qwen_api(**faults)
    try:
        r = run_bash([str(qwen / "scripts" / "test_qwen_api.sh")], env={"HOST": f"http://127.0.0.1:{srv.server_port}"})
    finally:
        srv.shutdown()
    fails = [line for line in r.stdout.splitlines() if line.startswith("FAIL")]
    assert r.returncode == 1, r.stdout + r.stderr
    for what in failing:
        assert any(what in line for line in fails), (what, fails)


def test_test_qwen_api_passes_a_correct_server(qwen):
    srv = fake_qwen_api()
    try:
        r = run_bash([str(qwen / "scripts" / "test_qwen_api.sh")], env={"HOST": f"http://127.0.0.1:{srv.server_port}"})
    finally:
        srv.shutdown()
    assert r.returncode == 0, r.stdout + r.stderr
    assert sum(line.startswith("PASS") for line in r.stdout.splitlines()) == 5, r.stdout
    assert "FAIL" not in r.stdout


@pytest.mark.parametrize("optimize", [[], ["-O"]], ids=["python", "python-O"])
def test_test_qwen_api_py_fails_swapped_reasoning_modes_even_under_O(qwen, optimize):
    """`python -O` drops every assert: the Python smoke test then passed this server."""
    pytest.importorskip("openai")
    import subprocess

    srv = fake_qwen_api(inverted=True)
    try:
        r = subprocess.run([sys.executable, *optimize, str(qwen / "scripts" / "test_qwen_api.py")],
                           env={**os.environ, "QWEN_BASE_URL": f"http://127.0.0.1:{srv.server_port}/v1"},
                           capture_output=True, text=True, timeout=120)
    finally:
        srv.shutdown()
    assert r.returncode == 1, r.stdout + r.stderr
    assert "PASS: reasoning" not in r.stdout, r.stdout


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


@pytest.mark.skipif(shutil.which("powershell") is None and shutil.which("pwsh") is None, reason="PowerShell not available")
def test_powershell_probe_reads_the_status_of_a_stream_that_never_ends():
    """The Windows launcher read the whole answer of /sse, so it never got past it (#48)."""
    import subprocess

    class Endless(GatedSSEHandler):
        def do_GET(self):
            if self.path == "/teapot":
                self.send_response(418)
                self.send_header("Content-Length", "0")
                return self.end_headers()
            if self.path == "/sse" and self.headers.get("Authorization") != "Bearer s3cret":
                return super().do_GET()
            self.send_response(200)
            self.end_headers()
            try:
                for _ in range(600):
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
                    time.sleep(0.1)
            except OSError:
                pass

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Endless)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        base = f"http://127.0.0.1:{srv.server_port}"
        code = (f". '{REPO / 'scripts/lib/suite_common.ps1'}'; Test-Http '{base}/sse' 3; Test-Http '{base}/sse' 3 's3cret'; "
                f"Test-Http '{base}/open' 3; Test-Http '{base}/teapot' 3; Test-Http 'http://127.0.0.1:{free_port()}/' 3")
        r = subprocess.run([shutil.which("powershell") or shutil.which("pwsh"), "-NoProfile", "-Command", code],
                           capture_output=True, text=True, timeout=45)
        assert r.stdout.split() == ["401", "200", "200", "418", "0"], r.stdout + r.stderr
    finally:
        srv.shutdown()


@pytest.mark.skipif(shutil.which("powershell") is None, reason="Windows PowerShell 5.1")
def test_powershell_logs_a_program_that_writes_to_stderr_and_goes_on(tmp_path):
    """A seeder's warning on stderr ended the Windows launcher before it started Phoenix."""
    import subprocess

    seeder = tmp_path / "seeder.py"
    seeder.write_text("import sys; print('out'); print('careful', file=sys.stderr); sys.exit(3)")
    code = (f"$ErrorActionPreference = 'Stop'; . '{REPO / 'scripts/lib/suite_common.ps1'}'; "
            f"Invoke-Logged '{tmp_path / 'log'}' '{sys.executable}' '{seeder}'; \"went on, exit $LASTEXITCODE\"")
    r = subprocess.run([shutil.which("powershell"), "-NoProfile", "-Command", code], capture_output=True, text=True, timeout=60)
    assert "went on, exit 3" in r.stdout, r.stdout + r.stderr
    log = (tmp_path / "log").read_text(encoding="utf-8-sig")
    assert "out" in log and "careful" in log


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


# ---------------------------------------------------------------- #227


class GatedSSEHandler(SSEHandler):
    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer s3cret":
            self.send_response(401)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        super().do_GET()


def test_up_http_sends_the_bearer_token_to_a_gated_endpoint():
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), GatedSSEHandler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        lib = (REPO / "scripts/lib/suite_common.sh").as_posix()
        url = f"http://127.0.0.1:{srv.server_port}/sse"
        anon = run_bash(["-c", f'source "{lib}"; up_http {url} 1'])
        authed = run_bash(["-c", f'source "{lib}"; up_http {url} 1 s3cret'])
        assert anon.stdout.strip() == "401"
        assert authed.stdout.strip() == "200"
    finally:
        srv.shutdown()


def test_compose_overlay_publishes_overridable_voice_ports_and_start_suite_exports_them():
    overlay = (REPO / "Qwen3.6/compose.librechat-workshop.yml").read_text(encoding="utf-8")
    assert "127.0.0.1:${SPEECH_MCP_PORT:-7711}:7711" in overlay
    assert "127.0.0.1:${SPEAK_PORT:-7712}:7712" in overlay
    start = (REPO / "scripts/start_suite.sh").read_text(encoding="utf-8")
    assert "export SPEAK_PORT SPEECH_MCP_PORT" in start
    windows = (REPO / "scripts/start_suite.ps1").read_text(encoding="utf-8")
    assert '$env:SPEAK_PORT = "$SpeakPort"' in windows and '$env:SPEECH_MCP_PORT = "$SpeechMcpPort"' in windows
    assert 'VOICE_API_TOKEN' in start


@pytest.mark.skipif(shutil.which("powershell") is not None or sys.platform == "win32",
                    reason="stop_suite force-kills listeners on well-known ports via powershell")
def test_stop_suite_stops_recorded_pids_on_posix(tmp_path):
    import subprocess

    root = tmp_path / "repo"
    shutil.copytree(REPO / "scripts", root / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__"))
    shutil.copytree(REPO / "Qwen3.6" / "scripts", root / "Qwen3.6" / "scripts")
    state = root / "scripts" / ".suite"
    state.mkdir(parents=True, exist_ok=True)
    proc = subprocess.Popen(["sleep", "300"])
    (state / "phoenix.pid").write_text(str(proc.pid))
    r = run_bash([str(root / "scripts" / "stop_suite.sh")], timeout=60)
    assert r.returncode == 0, r.stdout + r.stderr
    proc.wait(timeout=10)
    assert proc.returncode is not None
    assert not (state / "phoenix.pid").exists()


# ---------------------------------------------------------------- #281 Qwen API key in start_suite probes


class KeyedQwen(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ok = self.headers.get("Authorization") == "Bearer qwen-key"
        self.send_response(200 if ok else 401)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *a):
        pass


def _keyed_qwen():
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), KeyedQwen)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def test_qwen_state_distinguishes_running_needs_key_and_down():
    srv = _keyed_qwen()
    try:
        lib = (REPO / "scripts/lib/suite_common.sh").as_posix()
        url = f"http://127.0.0.1:{srv.server_port}/v1/models"
        out = lambda key: run_bash(["-c", f'source "{lib}"; qwen_state {url} {key}']).stdout.strip()  # noqa: E731
        assert out("") == "needs_key"        # keyed server, no key
        assert out("wrong") == "needs_key"
        assert out("qwen-key") == "running"
        down = run_bash(["-c", f'source "{lib}"; qwen_state http://127.0.0.1:{free_port()}/ x']).stdout.strip()
        assert down == "down"
    finally:
        srv.shutdown()


def _run_start_suite_qwen_only(tmp_path, port, key):
    root = tmp_path / "repo"
    shutil.copytree(REPO / "scripts", root / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__", ".suite"))
    (root / "Qwen3.6" / "scripts").mkdir(parents=True)
    marker = root / "second_server_started"
    (root / "Qwen3.6" / "scripts" / "start_qwen.sh").write_text(f"#!/usr/bin/env bash\ntouch '{marker.as_posix()}'\nexit 1\n", newline="\n")
    env = {"QWEN_PORT": str(port), "SUITE_STOP_AFTER": "qwen", "SUITE_POLL_SECONDS": "1"}
    if key:
        env["QWEN_API_KEY"] = key
    r = run_bash([str(root / "scripts" / "start_suite.sh")], env=env, timeout=60)
    return r, marker


def test_start_suite_never_starts_a_second_server_behind_a_401(tmp_path):
    srv = _keyed_qwen()
    try:
        r, marker = _run_start_suite_qwen_only(tmp_path, srv.server_port, key="")
        assert not marker.exists(), "a duplicate llama-server was launched after a 401"
        assert "401" in r.stdout and "QWEN_API_KEY" in r.stdout
    finally:
        srv.shutdown()


def test_start_suite_sends_the_key_and_reuses_the_running_server(tmp_path):
    srv = _keyed_qwen()
    try:
        r, marker = _run_start_suite_qwen_only(tmp_path, srv.server_port, key="qwen-key")
        assert not marker.exists()
        assert "already running" in r.stdout
    finally:
        srv.shutdown()


# ---------------------------------------------------------------- #22 voice token secure by default


def test_ensure_voice_token_generates_once_keeps_env_and_is_private(tmp_path):
    lib = (REPO / "scripts/lib/suite_common.sh").as_posix()
    state = (tmp_path / "state").as_posix()
    run = lambda env: run_bash(["-c", f'source "{lib}"; ensure_voice_token "{state}"; echo "$VOICE_API_TOKEN"'], env=env).stdout.strip()  # noqa: E731
    clean = {"VOICE_API_TOKEN": ""}
    t1 = run(clean)
    assert len(t1) == 64 and all(c in "0123456789abcdef" for c in t1)
    assert run(clean) == t1, "token must be stable across runs (it is stored)"
    assert run({"VOICE_API_TOKEN": "operator-token"}) == "operator-token"  # exported token wins
    if sys.platform != "win32":
        assert stat.S_IMODE(os.stat(tmp_path / "state" / "voice.token").st_mode) == 0o600


def test_compose_requires_the_voice_token_for_voice_and_librechat():
    overlay = (REPO / "Qwen3.6/compose.librechat-workshop.yml").read_text(encoding="utf-8")
    assert overlay.count("VOICE_API_TOKEN=${VOICE_API_TOKEN:?") == 2  # voice + api containers
    assert "VOICE_API_TOKEN=${VOICE_API_TOKEN:-}" not in overlay


def test_both_launchers_provision_the_token():
    assert "ensure_voice_token" in (REPO / "scripts/start_suite.sh").read_text(encoding="utf-8")
    assert "Ensure-VoiceToken" in (REPO / "scripts/start_suite.ps1").read_text(encoding="utf-8")


@pytest.mark.skipif(sys.platform != "win32", reason="uses icacls")
def test_powershell_voice_token_is_generated_once_and_an_exported_one_wins(tmp_path):
    import subprocess

    def token(exported=""):
        code = f". '{REPO / 'scripts/lib/suite_common.ps1'}'; Ensure-VoiceToken '{tmp_path / 'state'}'; $env:VOICE_API_TOKEN"
        r = subprocess.run([shutil.which("powershell"), "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", code],
                           env={**os.environ, "VOICE_API_TOKEN": exported}, capture_output=True, text=True, timeout=60)
        return r.stdout.strip()

    first = token()
    assert len(first) == 64 and (tmp_path / "state" / "voice.token").read_text() == first
    assert token() == first
    assert token("operator-token") == "operator-token"


@pytest.mark.skipif(sys.platform != "win32", reason="reads a Windows access list with icacls")
def test_powershell_voice_token_is_readable_only_by_the_current_user_by_sid(tmp_path):
    import subprocess

    ps = shutil.which("powershell")
    lib = REPO / "scripts/lib/suite_common.ps1"

    def run(code):
        return subprocess.run([ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", code],
                              env={**os.environ, "VOICE_API_TOKEN": ""}, capture_output=True, text=True, timeout=60)

    def sddl(path):
        out = tmp_path / "acl.txt"
        subprocess.run(["icacls", str(path), "/save", str(out)], capture_output=True, check=True)
        return out.read_bytes().decode("utf-16").splitlines()[1]

    sid = run("[System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value").stdout.strip()
    assert sid.startswith("S-1-")

    # A token file left by an earlier version, with the folder's inherited access.
    state = tmp_path / "state"
    state.mkdir()
    (state / "voice.token").write_text("a" * 64)
    assert "ID;" in sddl(state / "voice.token")  # inherited entries before

    r = run(f". '{lib}'; Ensure-VoiceToken '{state}'; $env:VOICE_API_TOKEN")
    assert r.returncode == 0 and r.stdout.strip() == "a" * 64
    acl = sddl(state / "voice.token")
    # Protected (no inheritance), and exactly one allow entry: the current user's SID.
    assert acl.startswith("D:P") and "ID;" not in acl
    assert acl.count("(A;") == 1 and sid in acl

    # A fresh token is restricted the same way.
    (state / "voice.token").unlink()
    assert len(run(f". '{lib}'; Ensure-VoiceToken '{state}'; $env:VOICE_API_TOKEN").stdout.strip()) == 64
    acl = sddl(state / "voice.token")
    assert acl.startswith("D:P") and acl.count("(A;") == 1 and sid in acl


@pytest.mark.skipif(sys.platform != "win32", reason="Windows PowerShell")
def test_powershell_private_acl_fails_loudly_when_icacls_cannot_apply_it(tmp_path):
    import subprocess

    lib = REPO / "scripts/lib/suite_common.ps1"
    missing = tmp_path / "no-such-folder" / "voice.token"
    r = subprocess.run([shutil.which("powershell"), "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command",
                        f". '{lib}'; try {{ Set-PrivateAcl '{missing}' '(R,W)'; 'applied' }} catch {{ 'refused: ' + $_ }}"],
                       capture_output=True, text=True, timeout=60)
    assert "refused: Could not restrict" in r.stdout


# ------------------------------------------------------------------ #327


def _argv_recording_curl(tmp_path, answers_anonymously):
    """A fake curl that logs argv and stdin; 401 until it is sent a token."""
    bin_ = tmp_path / "bin"
    bin_.mkdir(exist_ok=True)
    log = (tmp_path / "curl.log").as_posix()
    body = f'echo "argv: $*" >> "{log}"\nauth=""\n'
    body += f'if [[ " $* " == *" -K - "* ]]; then auth="$(cat)"; echo "stdin: $auth" >> "{log}"; fi\n'
    if answers_anonymously:
        body += "printf 200\n"
    else:
        body += 'if [[ "$auth" == *Bearer* ]]; then printf 200; else printf 401; fi\n'
    (bin_ / "curl").write_text("#!/usr/bin/env bash\n" + body, newline="\n")
    (bin_ / "curl").chmod(0o755)
    return {"PATH": f"{bin_}{os.pathsep}{os.environ['PATH']}"}


@pytest.mark.parametrize("answers_anonymously", [False, True])
def test_probe_token_never_appears_in_curl_argv(tmp_path, answers_anonymously):
    lib = (REPO / "scripts/lib/suite_common.sh").as_posix()
    env = _argv_recording_curl(tmp_path, answers_anonymously)
    r = run_bash(["-c", f'source "{lib}"; up_http http://x/ 3 SUPERSECRET-ARGV'], env=env)
    assert r.stdout.strip() == "200"
    log = (tmp_path / "curl.log").read_text()
    assert not any("SUPERSECRET" in line for line in log.splitlines() if line.startswith("argv:")), log
    # an endpoint that answers anonymously is never sent the token at all
    assert ("SUPERSECRET" in log) is not answers_anonymously


def test_start_suite_probes_the_port_qwen_moved_to(tmp_path):
    """A program already on QWEN_PORT must not be polled with the API key."""
    seen = []

    class Squatter(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append(self.headers.get("Authorization"))
            self.send_response(404)
            self.end_headers()

        def log_message(self, *a):
            pass

    squatter = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Squatter)
    ours = _keyed_qwen()
    for srv in (squatter,):
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    root = tmp_path / "repo"
    shutil.copytree(REPO / "scripts", root / "scripts", ignore=shutil.ignore_patterns("tests", "__pycache__", ".suite"))
    (root / "Qwen3.6" / "scripts").mkdir(parents=True)
    (root / "Qwen3.6" / "scripts" / "start_qwen.sh").write_text(
        f"#!/usr/bin/env bash\necho -n {ours.server_port} > .qwen_port\nsleep 8\n", newline="\n")
    try:
        r = run_bash([str(root / "scripts" / "start_suite.sh")], env={
            "QWEN_PORT": str(squatter.server_port), "QWEN_API_KEY": "qwen-key",
            "SUITE_STOP_AFTER": "qwen", "SUITE_POLL_SECONDS": "1"}, timeout=90)
        assert f":{ours.server_port}/v1/models" in r.stdout, r.stdout + r.stderr
        assert all(a is None for a in seen), seen
    finally:
        squatter.shutdown()
        ours.shutdown()
