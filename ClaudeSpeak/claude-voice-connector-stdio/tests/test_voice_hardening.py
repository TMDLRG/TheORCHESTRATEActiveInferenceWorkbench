"""Regression tests for #46 (stop unreachable), #128 (cancel/concurrency),
#129 (transcript UI rebinding / permissions / retention) and #130 (deps)."""

from __future__ import annotations

import asyncio
import json
import os
import re
import stat
import sys
import urllib.error
import urllib.request
from pathlib import Path
from types import SimpleNamespace

# Headless CI has no PortAudio/PulseAudio: importing sounddevice raises at import
# time. Tests never open a real device, so substitute an inert module.
try:
    import sounddevice  # noqa: F401
except Exception:  # pragma: no cover - environment dependent
    import types

    _sd = types.ModuleType("sounddevice")
    _sd.OutputStream = object
    _sd.query_devices = lambda *a, **k: []
    _sd.PortAudioError = RuntimeError
    sys.modules["sounddevice"] = _sd

import pytest

from claude_voice_connector.transcript_store import TranscriptStore
from claude_voice_connector.ui_server import TranscriptUIServer, request_allowed
from claude_voice_connector.voice_orchestrator import VoiceOrchestrator

ROOT = Path(__file__).resolve().parent.parent


# ------------------------------------------------------------------ #129


def _pcm(n=1000):
    return b"\x00\x01" * n


def test_transcript_files_are_private(tmp_path):
    if sys.platform == "win32":
        pytest.skip("POSIX permission bits")
    store = TranscriptStore(tmp_path / "data")
    eid = store.add_entry("secret", "v", "-5%", _pcm(), 22050, 10)
    assert stat.S_IMODE(os.stat(store.data_dir).st_mode) == 0o700
    assert stat.S_IMODE(os.stat(store.db_path).st_mode) == 0o600
    assert stat.S_IMODE(os.stat(store.get_audio_path(eid)).st_mode) == 0o600


def test_retention_prunes_oldest_and_removes_audio(tmp_path):
    store = TranscriptStore(tmp_path / "data", max_entries=2)
    ids = [store.add_entry(f"t{i}", "v", "", _pcm(), 22050, 1) for i in range(4)]
    assert store.count() == 2
    assert store.get_entry(ids[0]) is None
    assert not (store.audio_dir / f"{ids[0]}.wav").exists()
    assert (store.audio_dir / f"{ids[3]}.wav").exists()


def test_delete_entry_removes_row_and_wav(tmp_path):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    eid = store.add_entry("x", "v", "", _pcm(), 22050, 1)
    wav = store.get_audio_path(eid)
    assert store.delete_entry(eid) is True
    assert not wav.exists()
    assert store.delete_entry(eid) is False


def test_request_allowed_rejects_foreign_host_and_origin():
    ok = {"Host": "localhost:5858"}
    assert request_allowed(ok, 5858)
    assert not request_allowed({"Host": "attacker.example"}, 5858)
    assert not request_allowed({"Host": "attacker.example:5858"}, 5858)
    assert not request_allowed({"Host": "localhost:5858", "Origin": "https://evil.example"}, 5858)
    assert request_allowed({"Host": "127.0.0.1:5858", "Origin": "http://127.0.0.1:5858"}, 5858)


def test_request_allowed_honours_ui_token(monkeypatch):
    monkeypatch.setenv("VOICE_UI_TOKEN", "tok")
    assert not request_allowed({"Host": "localhost"}, 80)
    assert request_allowed({"Host": "localhost", "Authorization": "Bearer tok"}, 80)


def _get(url, host=None, method="GET"):
    req = urllib.request.Request(url, method=method)
    if host:
        req.add_header("Host", host)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def test_ui_server_blocks_dns_rebinding_and_serves_localhost(tmp_path):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    eid = store.add_entry("SECRET: my bank PIN is 1234", "v", "", _pcm(), 22050, 1)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        port = ui._httpd.server_port
        base = f"http://127.0.0.1:{port}"
        status, body = _get(f"{base}/api/transcripts", host="attacker.example")
        assert status == 403 and b"SECRET" not in body
        status, _ = _get(f"{base}/api/transcripts/{eid}/audio", host="attacker.example")
        assert status == 403
        status, body = _get(f"{base}/api/transcripts")
        assert status == 200 and b"SECRET" in body
        # DELETE endpoint: rebinding blocked, local call works.
        assert _get(f"{base}/api/transcripts/{eid}", host="attacker.example", method="DELETE")[0] == 403
        assert _get(f"{base}/api/transcripts/{eid}", method="DELETE")[0] == 200
        assert store.count() == 0
    finally:
        ui.stop()


# ------------------------------------------------------------------ #128


class FakeTTS:
    def __init__(self, gate: asyncio.Event | None = None):
        self.gate = gate

    async def synthesize(self, text, voice, rate):
        for i in range(2):
            if self.gate is not None and i == 1:
                await self.gate.wait()
            yield SimpleNamespace(data=b"\x00\x00" * 10, duration_ms=100)


class FakePlayer:
    def __init__(self, fail_start=False):
        self.calls: list[str] = []
        self.fail_start = fail_start

    def start(self):
        self.calls.append("start")
        if self.fail_start:
            raise RuntimeError("no device")

    def stop(self):
        self.calls.append("stop")

    async def write(self, data):
        self.calls.append("write")

    async def drain(self, timeout=30.0):
        self.calls.append("drain")
        return True


def _orch(tts, player):
    return VoiceOrchestrator(SimpleNamespace(voice="v", sample_rate_hz=22050), tts, player)


async def _collect(agen):
    return [e async for e in agen]


def test_cancelled_request_does_not_touch_successors_stream():
    async def scenario():
        gate = asyncio.Event()
        player = FakePlayer()
        o = _orch(FakeTTS(gate), player)
        a = asyncio.create_task(_collect(o.speak("first", "v")))
        await asyncio.sleep(0.05)  # A is parked mid-synthesis
        o.tts = FakeTTS()  # B synthesises without waiting
        b_events = await _collect(o.speak("second", "v"))
        player.calls.clear()  # only look at what A does *after* B finished
        gate.set()
        a_events = await a
        return a_events, b_events, player.calls

    a_events, b_events, calls_after = asyncio.run(scenario())
    assert [e["type"] for e in b_events] == ["complete"]
    assert [e["type"] for e in a_events] == ["stopped"]
    # The cancelled request must not append audio, drain or close B's stream.
    assert calls_after == []


def test_stop_reports_stopped_not_complete():
    async def scenario():
        gate = asyncio.Event()
        o = _orch(FakeTTS(gate), FakePlayer())
        t = asyncio.create_task(_collect(o.speak("hello", "v")))
        await asyncio.sleep(0.05)
        await o.stop()
        gate.set()
        return await t

    events = asyncio.run(scenario())
    assert [e["type"] for e in events] == ["stopped"]


def test_synthesis_error_releases_the_device():
    class BoomTTS:
        async def synthesize(self, *a):
            raise RuntimeError("boom")
            yield  # pragma: no cover

    player = FakePlayer()
    events = asyncio.run(_collect(_orch(BoomTTS(), player).speak("x", "v")))
    assert events[-1]["type"] == "error"
    assert player.calls[-1] == "stop"


def test_failed_stream_start_does_not_leave_stream_installed(monkeypatch):
    sd = pytest.importorskip("sounddevice", reason="PortAudio not available")
    from claude_voice_connector.audio_player import AudioPlayer
    from claude_voice_connector.config import ConnectorConfig

    class BadStream:
        def __init__(self, *a, **k):
            pass

        def start(self):
            raise RuntimeError("cannot open device")

        def close(self):
            pass

    monkeypatch.setattr(sd, "OutputStream", BadStream)
    player = AudioPlayer(ConnectorConfig())
    with pytest.raises(RuntimeError):
        player.start()
    assert player._stream is None


# ------------------------------------------------------------------ #46


def test_stop_speaking_is_handled_while_speak_is_running(capsys):
    from claude_voice_connector.mcp_server import MCPServer

    async def scenario():
        gate = asyncio.Event()
        stopped = asyncio.Event()

        class Orch:
            async def speak(self, text, voice, rate):
                await gate.wait()
                yield {"type": "stopped", "played_ms": 5}

            async def stop(self):
                stopped.set()
                gate.set()

        srv = MCPServer()
        srv._ready = True
        srv.orchestrator = Orch()
        speak = asyncio.create_task(srv._serve(
            {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
             "params": {"name": "speak", "arguments": {"text": "a long sentence"}}}))
        await asyncio.sleep(0.05)
        stop = asyncio.create_task(srv._serve(
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call",
             "params": {"name": "stop_speaking", "arguments": {}}}))
        await asyncio.wait_for(asyncio.gather(speak, stop), timeout=3)
        return stopped.is_set()

    assert asyncio.run(scenario()) is True
    out = [json.loads(l) for l in capsys.readouterr().out.splitlines() if l.strip()]
    by_id = {o["id"]: json.loads(o["result"]["content"][0]["text"]) for o in out}
    assert by_id[2]["success"] is True
    assert by_id[1]["success"] is False and by_id[1]["stopped"] is True  # not "complete"


# ------------------------------------------------------------------ #130


def test_pyproject_declares_the_piper_import():
    tomllib = pytest.importorskip("tomllib")
    deps = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["dependencies"]
    names = {re.split(r"[<>=!~ ;\[]", d, 1)[0].lower().replace("_", "-") for d in deps}
    src = (ROOT / "src" / "claude_voice_connector" / "piper_tts.py").read_text(encoding="utf-8")
    assert "from piper" in src or "import piper" in src
    assert "piper-tts" in names, "piper_tts.py imports piper but pyproject does not declare piper-tts"
