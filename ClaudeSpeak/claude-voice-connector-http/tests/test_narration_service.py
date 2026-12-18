"""The job API the chapter narrator relies on, and the warm-up at start.

The Phoenix narrator reads a chapter as short segments, one job each: submit, poll the
status, fetch the WAV, and stop the segment it asked for ahead when the learner presses
Stop.  The service also loads the default voice when it starts, so that the first
sentence does not pay for the model load (7 s cold, 0.3 s warm on the workshop machine).
"""
from __future__ import annotations

import asyncio
import threading
import time

from starlette.testclient import TestClient

import jobs as jobs_mod
import server as http_server
from jobs import JobStore


def _gated_run(gate: threading.Event):
    """A fake Piper run that waits for ``gate`` and returns the job's text as audio."""

    def run(self, job):
        gate.wait(5)
        return b"RIFF" + job.text.encode(), 22050, 1000

    return run


def _wait_status(client, jid, wanted, attempts=500):
    for _ in range(attempts):
        status = client.get(f"/voice/status/{jid}").json()["status"]
        if status == wanted:
            return status
        time.sleep(0.01)
    return status


# ---------------------------------------------------------------- the job API, per segment


def test_segments_come_back_in_order_each_as_its_own_audio(monkeypatch):
    gate = threading.Event()
    gate.set()
    monkeypatch.setattr(JobStore, "_run_piper", _gated_run(gate))
    segments = ["First segment. ", "Second one, a bit longer. ", "Third."]
    with TestClient(http_server.app) as client:
        ids = [client.post("/voice/submit", json={"text": s}).json()["job_id"] for s in segments]
        assert len(set(ids)) == 3
        audio = []
        for jid in ids:
            assert _wait_status(client, jid, "done") == "done"
            r = client.get(f"/voice/play/{jid}.wav")
            assert r.status_code == 200 and r.headers["content-type"] == "audio/wav"
            audio.append(r.content)
    assert audio == [b"RIFF" + s.encode() for s in segments]


def test_stop_endpoint_stops_only_the_named_job(monkeypatch):
    gate = threading.Event()
    monkeypatch.setattr(JobStore, "_run_piper", _gated_run(gate))
    with TestClient(http_server.app) as client:
        playing = client.post("/voice/submit", json={"text": "segment one"}).json()["job_id"]
        ahead = client.post("/voice/submit", json={"text": "segment two"}).json()["job_id"]
        r = client.post(f"/voice/stop/{ahead}")
        assert r.status_code == 200 and r.json() == {"stopped": [ahead]}
        assert client.get(f"/voice/status/{ahead}").json()["status"] == "stopped"
        assert client.get(f"/voice/play/{ahead}.wav").status_code == 410
        gate.set()
        assert _wait_status(client, playing, "done") == "done"
        assert client.get(f"/voice/play/{playing}.wav").content == b"RIFFsegment one"


def test_stop_endpoint_unknown_job_is_404():
    with TestClient(http_server.app) as client:
        assert client.post("/voice/stop/not-a-job").status_code == 404


def test_stop_endpoint_requires_the_token(monkeypatch):
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    with TestClient(http_server.app) as client:
        assert client.post("/voice/stop/whatever").status_code == 401
        bad = client.post("/voice/stop/whatever", headers={"Authorization": "Bearer nope"})
        assert bad.status_code == 401
        good = client.post("/voice/stop/whatever", headers={"Authorization": "Bearer s3cret"})
        assert good.status_code == 404  # past the gate: the job is simply unknown


# ---------------------------------------------------------------- warm-up


class _FakeTTS:
    def __init__(self, fail: bool = False):
        self.fail = fail
        self.calls: list[tuple[str, str]] = []

    def iter_pcm_sync(self, text, voice=None, rate=None):
        self.calls.append((text, voice))
        if self.fail:
            raise RuntimeError("/abs/models/en.onnx is not a model")
        yield b"\x00\x00"


def _store_with(monkeypatch, tts):
    store = JobStore()
    monkeypatch.setattr(store, "_piper_lazy", lambda: tts)
    return store


def test_warm_up_loads_the_default_voice_and_synthesizes_once(monkeypatch):
    tts = _FakeTTS()
    store = _store_with(monkeypatch, tts)
    assert store.warm_state == "cold"
    assert store.warm_up() == "warm"
    assert tts.calls == [(jobs_mod.WARMUP_TEXT, "en_GB-jenny_dioco-medium")]


def test_a_failed_warm_up_is_not_fatal(monkeypatch):
    store = _store_with(monkeypatch, _FakeTTS(fail=True))
    assert store.warm_up() == "failed"


def test_warm_up_is_skipped_when_the_model_is_not_installed(monkeypatch, tmp_path):
    monkeypatch.setenv("VOICE_MODELS_DIR", str(tmp_path))  # no .onnx here
    tts = _FakeTTS()
    store = _store_with(monkeypatch, tts)
    assert store.warm_up() == "skipped"
    assert tts.calls == []


def test_the_service_warms_up_at_start_and_healthz_says_so(monkeypatch):
    monkeypatch.setenv("VOICE_WARMUP", "1")
    tts = _FakeTTS()
    store = _store_with(monkeypatch, tts)
    monkeypatch.setattr(http_server, "JOBS", store)

    async def start():
        async with http_server.lifespan(http_server.app):
            await http_server.app.state.warmup_task

    asyncio.run(start())
    assert store.warm_state == "warm"
    assert len(tts.calls) == 1
    assert TestClient(http_server.app).get("/healthz").json()["warmup"] == "warm"


def test_warm_up_can_be_turned_off(monkeypatch):
    tts = _FakeTTS()
    store = _store_with(monkeypatch, tts)
    monkeypatch.setattr(http_server, "JOBS", store)  # VOICE_WARMUP=0 from conftest

    async def start():
        async with http_server.lifespan(http_server.app):
            return http_server.app.state.warmup_task

    assert asyncio.run(start()) is None
    assert tts.calls == []
    assert TestClient(http_server.app).get("/healthz").json()["warmup"] == "cold"


def test_warm_up_and_a_job_share_one_engine(monkeypatch):
    """The warm-up thread and a job's worker thread can ask for the engine at once; a
    second engine would have its own, cold, model cache."""
    import claude_voice_connector.piper_tts as piper_tts

    made = []
    entered = threading.Event()
    release = threading.Event()

    class SlowPiper:
        def __init__(self, _config):
            made.append(self)
            entered.set()
            release.wait(0.5)

    monkeypatch.setattr(piper_tts, "PiperTTS", SlowPiper)
    store = JobStore()
    got = []
    first = threading.Thread(target=lambda: got.append(store._piper_lazy()))
    first.start()
    assert entered.wait(5)
    second = threading.Thread(target=lambda: got.append(store._piper_lazy()))
    second.start()
    release.set()
    first.join(5)
    second.join(5)
    assert len(made) == 1
    assert got[0] is got[1]
