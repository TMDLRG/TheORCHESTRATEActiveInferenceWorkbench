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

# conftest.py substitutes an inert sounddevice module where PortAudio is missing.

import numpy as np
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
    tok = {"Authorization": "Bearer tok"}
    ok = {"Host": "localhost:5858", **tok}
    assert request_allowed(ok, 5858, "tok")
    assert not request_allowed({"Host": "attacker.example", **tok}, 5858, "tok")
    assert not request_allowed({"Host": "attacker.example:5858", **tok}, 5858, "tok")
    assert not request_allowed({"Host": "localhost:5858", "Origin": "https://evil.example", **tok}, 5858, "tok")
    assert request_allowed({"Host": "127.0.0.1:5858", "Origin": "http://127.0.0.1:5858", **tok}, 5858, "tok")


def test_request_allowed_needs_the_token():
    assert not request_allowed({"Host": "localhost"}, 80, "tok")
    assert not request_allowed({"Host": "localhost", "Authorization": "Bearer nope"}, 80, "tok")
    assert request_allowed({"Host": "localhost", "Authorization": "Bearer tok"}, 80, "tok")
    # No token at all is not "open": it lets nothing through (#129).
    assert not request_allowed({"Host": "localhost"}, 80, None)
    assert not request_allowed({"Host": "localhost", "Authorization": "Bearer "}, 80, "")


def _get(url, host=None, method="GET", headers=None):
    req = urllib.request.Request(url, method=method, headers=dict(headers or {}))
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
        tok = {"Authorization": f"Bearer {ui.token}"}
        status, body = _get(f"{base}/api/transcripts", host="attacker.example", headers=tok)
        assert status == 403 and b"SECRET" not in body  # the token does not lift the Host check
        status, body = _get(f"{base}/api/transcripts", headers=tok)
        assert status == 200 and b"SECRET" in body
        # DELETE endpoint: rebinding blocked, local call with the token works.
        assert _get(f"{base}/api/transcripts/{eid}", host="attacker.example", method="DELETE", headers=tok)[0] == 403
        assert _get(f"{base}/api/transcripts/{eid}", method="DELETE", headers=tok)[0] == 200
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
    def __init__(self, fail_start=False, drain_gate=None):
        self.calls: list[str] = []
        self.fail_start = fail_start
        self.drain_gate = drain_gate

    def start(self):
        self.calls.append("start")
        if self.fail_start:
            raise RuntimeError("no device")

    def stop(self):
        self.calls.append("stop")

    async def write(self, data, cancelled=None):
        self.calls.append("write")

    async def drain(self, timeout=30.0, cancelled=None):
        self.calls.append("drain")
        gate = self.drain_gate  # captured: tests may swap it for later requests
        if gate is not None:
            while not gate.is_set():
                if cancelled is not None and cancelled():
                    return False
                await asyncio.sleep(0.01)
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
    # piper_tts.py uses piper.config.SynthesisConfig and AudioChunk.audio_int16_bytes. piper-tts
    # 1.2.0 has neither; both arrived in 1.3.0, so a lower floor installs a piper the code cannot run.
    assert "SynthesisConfig" in src and "audio_int16_bytes" in src
    (piper,) = [d for d in deps if re.split(r"[<>=!~ ;\[]", d, 1)[0].lower().replace("_", "-") == "piper-tts"]
    floor = re.search(r">=\s*([0-9][0-9.]*)", piper)
    assert floor and tuple(int(x) for x in floor.group(1).split(".")) >= (1, 3), piper


# ------------------------------------------------------------------ #226


def test_stop_during_drain_reports_stopped_and_does_not_stop_the_player():
    async def scenario():
        gate = asyncio.Event()  # never set: drain would block until cancelled
        player = FakePlayer(drain_gate=gate)
        o = _orch(FakeTTS(), player)
        t = asyncio.create_task(_collect(o.speak("hello", "v")))
        for _ in range(100):
            if "drain" in player.calls:
                break
            await asyncio.sleep(0.01)
        assert "drain" in player.calls
        await o.stop()
        events = await asyncio.wait_for(t, 3)
        return events, player.calls

    events, calls = asyncio.run(scenario())
    assert [e["type"] for e in events] == ["stopped"]  # was ["complete"]
    assert calls.count("stop") == 1  # only the explicit o.stop(); the request did not stop again


def test_superseded_request_in_drain_does_not_cut_the_new_playback():
    async def scenario():
        gate = asyncio.Event()
        player = FakePlayer(drain_gate=gate)
        o = _orch(FakeTTS(), player)
        a = asyncio.create_task(_collect(o.speak("first", "v")))
        for _ in range(100):
            if "drain" in player.calls:
                break
            await asyncio.sleep(0.01)
        # B arrives while A drains; B's own drain completes immediately
        player.drain_gate = None
        b_events = await _collect(o.speak("second", "v"))
        player.calls.clear()
        a_events = await asyncio.wait_for(a, 3)
        return a_events, b_events, player.calls

    a_events, b_events, calls_after_b = asyncio.run(scenario())
    assert [e["type"] for e in a_events] == ["stopped"]
    assert [e["type"] for e in b_events] == ["complete"]
    assert "stop" not in calls_after_b  # A must not stop the player after B finished/started



# ------------------------------------------------------------------ #182


def test_piper_voice_name_cannot_escape_the_models_dir(tmp_path):
    from claude_voice_connector.config import ConnectorConfig
    from claude_voice_connector.piper_tts import PiperTTS

    models = tmp_path / "models"
    models.mkdir()
    (tmp_path / "evil.onnx").write_bytes(b"x")
    (models / "en_US-amy-medium.onnx").write_bytes(b"x")
    tts = PiperTTS(ConnectorConfig(), models_dir=models)

    assert tts._get_model_path("en_US-amy-medium") == (models / "en_US-amy-medium.onnx").resolve()
    for bad in ["../evil", "..\\evil", "/etc/passwd", "C:\\x\\evil", "a/b", "", "x" * 200, "..", None, 5]:
        with pytest.raises(ValueError):
            tts._get_model_path(bad)


# ------------------------------------------------------------------ event-loop starvation


def test_piper_synthesis_does_not_block_the_event_loop(monkeypatch, tmp_path):
    """Found with the real stack: synthesize() ran Piper's blocking generator on
    the event loop, so `stop_speaking` waited for the whole utterance (5.8 s)."""
    import time
    import types

    from claude_voice_connector.config import ConnectorConfig
    from claude_voice_connector.piper_tts import PiperTTS

    fake_cfg = types.ModuleType("piper.config")
    fake_cfg.SynthesisConfig = lambda **kw: kw
    monkeypatch.setitem(sys.modules, "piper", types.ModuleType("piper"))
    monkeypatch.setitem(sys.modules, "piper.config", fake_cfg)

    class SlowVoice:
        config = types.SimpleNamespace(sample_rate=22050)

        def synthesize(self, text, cfg):
            for _ in range(3):
                time.sleep(0.25)  # blocking CPU work per sentence
                yield types.SimpleNamespace(audio_int16_bytes=b"\x00\x00" * 100)

    tts = PiperTTS(ConnectorConfig(), models_dir=tmp_path)
    monkeypatch.setattr(tts, "_load_voice", lambda v: SlowVoice())

    async def scenario():
        ticks = 0
        stop = False

        async def ticker():
            nonlocal ticks
            while not stop:
                await asyncio.sleep(0.02)
                ticks += 1

        t = asyncio.create_task(ticker())
        chunks = [c async for c in tts.synthesize("hello. there. friend.", "en_US-amy-medium")]
        stop = True
        await t
        return ticks, chunks

    ticks, chunks = asyncio.run(scenario())
    assert len([c for c in chunks if c.data]) == 3
    assert ticks >= 20, f"event loop starved during synthesis (only {ticks} ticks in ~0.75 s)"


# ------------------------------------------------------------------ #327


def test_sanitizer_keeps_words_apart_at_a_non_breaking_space():
    from claude_voice_connector.mcp_server import _sanitize_text

    assert _sanitize_text("10\u00a0km\u200b") == "10 km"


def test_ui_delete_with_a_malformed_id_gets_404(tmp_path):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        base = f"http://127.0.0.1:{ui._httpd.server_port}/api/transcripts"
        tok = {"Authorization": f"Bearer {ui.token}"}
        # superscript two passes str.isdigit(); the long one overflows SQLite
        for bad in ("%C2%B2", "9" * 30):
            assert _get(f"{base}/{bad}", method="DELETE", headers=tok)[0] == 404
    finally:
        ui.stop()


def test_ui_with_a_token_is_usable_from_a_browser(tmp_path, monkeypatch):
    import http.client

    monkeypatch.setenv("VOICE_UI_TOKEN", "t0k en;x")
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    store.add_entry("SECRET note", "v", "", _pcm(), 22050, 1)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        port = ui._httpd.server_port

        def call(method, path, body=None, headers={}):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            c.request(method, path, body, headers)
            r = c.getresponse()
            return r.status, r.getheader("Set-Cookie"), r.read()

        status, _, page = call("GET", "/")
        assert status == 200 and b'action="/login"' in page and b"SECRET" not in page
        assert call("GET", "/api/transcripts")[0] == 403
        form = {"Content-Type": "application/x-www-form-urlencoded"}
        assert call("POST", "/login", "token=wrong", form)[0] == 403
        assert call("POST", "/login", "token=t0k+en%3Bx", {**form, "Origin": "https://evil.example"})[0] == 403
        status, cookie, _ = call("POST", "/login", "token=t0k+en%3Bx", form)
        assert status == 303 and "HttpOnly" in cookie and "SameSite=Strict" in cookie
        status, _, body = call("GET", "/api/transcripts", headers={"Cookie": cookie.split(";")[0]})
        assert status == 200 and b"SECRET" in body
    finally:
        ui.stop()


# ------------------------------------------------------------------ #326


@pytest.mark.parametrize("how", ["supersede", "stop"])
def test_cancelled_speak_never_writes_its_pending_chunk(monkeypatch, how):
    """A speak held in the backpressure loop must not add its audio to the
    buffer after it was superseded or stopped. Real player and orchestrator;
    only the sound device is faked."""
    from unittest.mock import MagicMock

    from claude_voice_connector import audio_player
    from claude_voice_connector.config import ConnectorConfig

    monkeypatch.setattr(audio_player, "sd", MagicMock())
    config = ConnectorConfig()
    player = audio_player.AudioPlayer(config)
    high = player._buffer_high_water
    full = (np.full(high + 100, 1, dtype=np.int16)).tobytes()

    class TTS:
        async def synthesize(self, text, voice, rate):
            chunks = [full, full] if text == "A" else [np.full(10, 2, dtype=np.int16).tobytes()]
            for data in chunks:
                yield SimpleNamespace(data=data, duration_ms=10)

    orch = VoiceOrchestrator(config, TTS(), player)

    async def consume(text):
        return [e async for e in orch.speak(text)]

    async def scenario():
        a = asyncio.create_task(consume("A"))
        await asyncio.sleep(0.05)  # A's second chunk is now waiting for room
        if how == "supersede":
            b = asyncio.create_task(consume("B"))
        else:
            await orch.stop()
            player.start()  # the device is in use again
        events = await asyncio.wait_for(a, 5)
        buffered = player.ring_buffer.read(player.ring_buffer.capacity)
        if how == "supersede":
            await orch.stop()
            await asyncio.wait_for(b, 5)
        return events, buffered

    events, buffered = asyncio.run(scenario())
    assert events[-1]["type"] == "stopped"
    assert 1 not in buffered, f"stale audio from the cancelled request: {len(buffered)} samples"
    assert len(buffered) == (10 if how == "supersede" else 0)


# ------------------------------------------------------------------ #129 re-check: no token by default


def _ui(tmp_path, text="SECRET: my bank PIN is 1234"):
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    eid = store.add_entry(text, "v", "", _pcm(), 22050, 1)
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    return store, eid, ui


def test_ui_without_voice_ui_token_refuses_other_local_processes(tmp_path, monkeypatch):
    """With no VOICE_UI_TOKEN (the default) any local process could read every
    transcript and WAV over loopback. Now a token is generated and required."""
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    store, eid, ui = _ui(tmp_path)
    try:
        base = f"http://127.0.0.1:{ui._httpd.server_port}"
        for path, method in [("/api/transcripts", "GET"), (f"/api/transcripts/{eid}/audio", "GET"),
                             ("/api/health", "GET"), (f"/api/transcripts/{eid}", "DELETE")]:
            status, body = _get(base + path, method=method)
            assert status == 403 and b"SECRET" not in body, (path, status)
        assert store.count() == 1
        status, page = _get(base + "/")
        assert status == 200 and b'action="/login"' in page and b"SECRET" not in page

        token_file = store.data_dir / "ui_token"
        token = token_file.read_text().strip()
        assert token == ui.token and len(token) >= 32
        if sys.platform != "win32":
            assert stat.S_IMODE(os.stat(token_file).st_mode) == 0o600
        tok = {"Authorization": f"Bearer {token}"}
        status, body = _get(base + "/api/transcripts", headers=tok)
        assert status == 200 and b"SECRET" in body
        assert _get(f"{base}/api/transcripts/{eid}/audio", headers=tok)[0] == 200
    finally:
        ui.stop()


def test_ui_sign_in_link_sets_the_cookie_and_leaves_the_address_bar(tmp_path, monkeypatch):
    import http.client

    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    store, eid, ui = _ui(tmp_path)
    try:
        port = ui._httpd.server_port

        def call(path, headers={}):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            c.request("GET", path, headers=headers)
            r = c.getresponse()
            return r.status, r.getheader("Location"), r.getheader("Set-Cookie"), r.read()

        status, _, cookie, page = call("/?token=" + "x" * 43)
        assert status == 403 and cookie is None and b"SECRET" not in page
        status, location, cookie, _ = call(f"/?token={ui.token}")
        assert status == 303 and location == "/"
        assert "HttpOnly" in cookie and "SameSite=Strict" in cookie
        jar = {"Cookie": cookie.split(";")[0]}
        status, _, _, body = call("/api/transcripts", jar)
        assert status == 200 and b"SECRET" in body
        assert call(f"/api/transcripts/{eid}/audio", jar)[0] == 200
        status, _, _, page = call("/", jar)
        assert status == 200 and b"Spoken History" in page
        # The cookie does not lift the DNS-rebinding check.
        assert call("/api/transcripts", {**jar, "Host": "attacker.example"})[0] == 403
        assert call(f"/?token={ui.token}", {"Host": "attacker.example"})[0] == 403
    finally:
        ui.stop()


def test_ui_token_survives_restarts_and_voice_ui_token_overrides_it(tmp_path, monkeypatch):
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    store, _, ui = _ui(tmp_path)
    first = ui.token
    ui.stop()
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        assert ui.token == first  # the browser cookie and sign-in link keep working
    finally:
        ui.stop()

    monkeypatch.setenv("VOICE_UI_TOKEN", "mine-0123456789")
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        base = f"http://127.0.0.1:{ui._httpd.server_port}/api/transcripts"
        assert ui.token == "mine-0123456789"
        assert _get(base, headers={"Authorization": f"Bearer {first}"})[0] == 403
        assert _get(base, headers={"Authorization": "Bearer mine-0123456789"})[0] == 200
    finally:
        ui.stop()


def test_ui_stays_off_when_no_token_can_be_kept(tmp_path, monkeypatch):
    """Fail closed: if the token file cannot be written the UI does not serve at all."""
    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    store = TranscriptStore(tmp_path / "data", max_entries=0)
    (store.data_dir / "ui_token").mkdir()  # cannot be read as, or replaced by, a file
    ui = TranscriptUIServer(store, host="127.0.0.1", port=0)
    ui.start()
    try:
        assert ui._httpd is None and ui.token is None
    finally:
        ui.stop()


def test_ui_sign_in_link_command(tmp_path, monkeypatch, capsys):
    from claude_voice_connector import ui_server

    monkeypatch.delenv("VOICE_UI_TOKEN", raising=False)
    assert ui_server.main(["--data-dir", str(tmp_path / "none")]) == 1
    assert "No token yet" in capsys.readouterr().err

    store, _, ui = _ui(tmp_path)
    ui.stop()
    assert ui_server.main(["--data-dir", str(store.data_dir), "--port", "5999"]) == 0
    assert capsys.readouterr().out.strip() == f"http://127.0.0.1:5999/?token={ui.token}"

    opened = []
    monkeypatch.setattr("webbrowser.open", opened.append)
    assert ui_server.main(["--data-dir", str(store.data_dir), "--open"]) == 0
    page = store.data_dir / "ui_sign_in.html"
    assert opened == [page.resolve().as_uri()]  # the token is in the 0600 file, not on a command line
    assert ui.token in page.read_text() and ui.token not in opened[0]
    if sys.platform != "win32":
        assert stat.S_IMODE(os.stat(page).st_mode) == 0o600

    monkeypatch.setenv("VOICE_UI_TOKEN", "mine-0123456789")
    assert ui_server.main(["--data-dir", str(store.data_dir)]) == 0
    assert capsys.readouterr().out.strip().endswith("?token=mine-0123456789")
