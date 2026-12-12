"""The MCP smoke test must catch broken servers and survive LF-framed SSE (#182)."""
from __future__ import annotations

import json
import shutil
import subprocess
import threading
import http.server
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SMOKE = REPO / "Qwen3.6" / "scripts" / "mcp_smoke.mjs"
NODE = shutil.which("node")
pytestmark = pytest.mark.skipif(NODE is None, reason="node not available")


class Mock(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    eol = "\n"  # LF framing: the old CRLF-only parser hung on this
    broken_tools_list = False
    split = False  # write SSE bytes one at a time (TCP may split "\r" from "\n")
    sessions: dict = {}

    def log_message(self, *a):
        pass

    @staticmethod
    def write_frame(wfile, data: bytes):
        import time as _t

        if Mock.split:
            # Flush right after every "\r" so it travels in a TCP segment of its own
            # (byte-by-byte writes hit Nagle/delayed-ACK stalls of ~40 ms per byte on Linux).
            parts = data.replace(b"\r", b"\r\x00").split(b"\x00")
            for part in parts:
                if part:
                    wfile.write(part)
                    wfile.flush()
                    _t.sleep(0.15)
        else:
            wfile.write(data)
            wfile.flush()

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        e = self.eol
        # Register the stream BEFORE announcing the endpoint: the client may POST as soon
        # as the first bytes arrive (slow/split writes made this race visible).
        Mock.sessions["wfile"] = self.wfile
        Mock.sessions["done"] = threading.Event()
        Mock.write_frame(self.wfile, f"event: endpoint{e}data: /messages/?s=1{e}{e}".encode())
        Mock.sessions["done"].wait(15)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        msg = json.loads(self.rfile.read(n) or b"{}")
        if not self.path.startswith("/messages/?s=1"):  # a corrupted endpoint must not "work by luck"
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(202)
        self.send_header("Content-Length", "0")
        self.end_headers()
        method, mid = msg.get("method"), msg.get("id")
        if mid is None:
            return
        if method == "initialize":
            reply = {"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {}}}
        elif method == "tools/list":
            reply = ({"jsonrpc": "2.0", "result": {}} if Mock.broken_tools_list
                     else {"jsonrpc": "2.0", "id": mid, "result": {"tools": [{"name": "speak"}]}})
        else:
            return
        e = self.eol
        Mock.write_frame(Mock.sessions["wfile"], f"event: message{e}data: {json.dumps(reply)}{e}{e}".encode())


def run_smoke(eol="\n", broken=False, args=(), port=None, timeout_ms="10000", split=False):  # noqa
    Mock.eol, Mock.broken_tools_list, Mock.split = eol, broken, split
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Mock)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        import os

        env = {**os.environ, "MCP_PORT": str(port or srv.server_port), "MCP_TIMEOUT_MS": timeout_ms}
        return subprocess.run([NODE, str(SMOKE), *args], env=env, capture_output=True, text=True, timeout=30)
    finally:
        if "done" in Mock.sessions:
            Mock.sessions["done"].set()
        srv.shutdown()
        srv.server_close()
        Mock.sessions.clear()


@pytest.mark.parametrize("eol", ["\n", "\r\n"])
def test_passes_against_a_healthy_server_with_lf_or_crlf_framing(eol):
    r = run_smoke(eol=eol, args=["--expect-tool", "speak"])
    assert r.returncode == 0, r.stdout + r.stderr
    assert "tools/list ok" in r.stdout


def test_fails_when_tools_list_is_broken_even_though_initialize_works():
    r = run_smoke(broken=True, timeout_ms="2000")
    assert r.returncode in (1, 2), r.stdout + r.stderr  # id-less reply: never a PASS
    assert "PASS" not in r.stdout


def test_missing_expected_tool_is_a_failure():
    r = run_smoke(args=["--expect-tool", "nope"])
    assert r.returncode == 2 and "nope" in r.stderr


def test_connect_failure_times_out_with_exit_1():
    r = run_smoke(port=1, timeout_ms="1500")
    assert r.returncode == 1


def test_shell_wrapper_targets_the_shipped_voice_server_by_default():
    text = (REPO / "Qwen3.6/scripts/test_orchestrate_mcp.sh").read_text(encoding="utf-8")
    assert "7711" in text and "mcp_smoke.mjs" in text and "tools/list" in text


def test_crlf_frames_split_across_tcp_chunks_still_parse():
    """Found against the real MCP SSE server: a chunk boundary between \r and \n
    produced a bogus blank line and a corrupt endpoint."""
    r = run_smoke(eol="\r\n", split=True, args=["--expect-tool", "speak"])
    assert r.returncode == 0, r.stdout + r.stderr
