"""Regression tests for the voice service audit findings (#22, #46, #81, #119)."""
from __future__ import annotations

import asyncio
import threading

import pytest
from starlette.testclient import TestClient

import jobs as jobs_mod
import mcp_sse_server
import security
import server as http_server
from jobs import JobStore


def _json(result):
    import json

    return json.loads(result[0].text)


def _fake_run(wav=b"RIFFfake", gate: threading.Event | None = None, exc: Exception | None = None):
    def run(self, job):
        if gate is not None:
            gate.wait(5)
        if exc is not None:
            raise exc
        return wav, 22050, 1000

    return run


# ---------------------------------------------------------------- #46 stop


def test_stop_during_synthesis_does_not_resurrect_job(monkeypatch):
    gate = threading.Event()
    monkeypatch.setattr(JobStore, "_run_piper", _fake_run(gate=gate))
    store = JobStore()

    async def scenario():
        job, _ = store.submit("hello there", "piper_jenny", None)
        for _ in range(100):  # wait until the worker picked it up
            if job.status == "synthesizing":
                break
            await asyncio.sleep(0.01)
        assert job.status == "synthesizing"
        assert store.stop(job.id) == [job.id]
        gate.set()
        await asyncio.sleep(0.2)
        return job

    job = asyncio.run(scenario())
    assert job.status == "stopped"
    assert job.wav == b""
    assert job.text == ""


def test_play_endpoint_refuses_stopped_job(monkeypatch):
    gate = threading.Event()
    monkeypatch.setattr(JobStore, "_run_piper", _fake_run(gate=gate))
    with TestClient(http_server.app) as client:
        r = client.post("/voice/submit", json={"text": "hi", "voice": "piper_jenny"})
        jid = r.json()["job_id"]
        http_server.JOBS.stop(jid)
        gate.set()
        assert client.get(f"/voice/play/{jid}.wav").status_code == 410


# ---------------------------------------------------------------- #22 / #46 exposure


def test_default_bind_is_loopback():
    assert security.bind_host("CLAUDE_SPEAK_HOST") == "127.0.0.1"
    assert security.bind_host("SPEECH_MCP_HOST") == "127.0.0.1"


def test_exposed_without_token_warns(monkeypatch):
    assert "NO authentication" in security.exposure_warning("0.0.0.0")  # insecure opt-out is loud
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    assert security.exposure_warning("0.0.0.0") is None


def test_cors_is_not_wildcard():
    with TestClient(http_server.app) as client:
        evil = client.options(
            "/speak",
            headers={"Origin": "https://evil.example", "Access-Control-Request-Method": "POST"},
        )
        assert evil.headers.get("access-control-allow-origin") not in ("*", "https://evil.example")
        ok = client.options(
            "/speak",
            headers={"Origin": "http://localhost:3080", "Access-Control-Request-Method": "POST"},
        )
        assert ok.headers.get("access-control-allow-origin") == "http://localhost:3080"


def test_speak_requires_token_when_configured(monkeypatch):
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    with TestClient(http_server.app) as client:
        assert client.post("/speak", json={"text": "x"}).status_code == 401
        assert client.post("/voice/submit", json={"text": "x"}).status_code == 401
        bad = client.post("/speak", json={"text": "x"}, headers={"Authorization": "Bearer nope"})
        assert bad.status_code == 401
        assert client.get("/healthz").status_code == 200  # probes stay open


def test_queue_hides_ids_and_text_unless_authenticated(monkeypatch):
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    gate = threading.Event()
    monkeypatch.setattr(JobStore, "_run_piper", _fake_run(gate=gate))
    hdr = {"Authorization": "Bearer s3cret"}
    with TestClient(http_server.app) as client:
        r = client.post("/voice/submit", json={"text": "SECRET: bank PIN 1234"}, headers=hdr)
        assert r.status_code == 200
        anon = client.get("/voice/queue").json()["jobs"]
        assert anon, "queue should list the job's existence"
        for entry in anon:
            assert "job_id" not in entry and "text_head" not in entry
        assert "SECRET" not in client.get("/voice/queue").text
        priv = client.get("/voice/queue", headers=hdr).json()["jobs"]
        assert any("SECRET" in e["text_head"] for e in priv)
        gate.set()


def test_open_mode_queue_never_returns_text():
    gate = threading.Event()
    with TestClient(http_server.app) as client:
        jobs_mod.JobStore._run_piper = _fake_run(gate=gate)
        client.post("/voice/submit", json={"text": "SECRET text"})
        assert "SECRET" not in client.get("/voice/queue").text
        gate.set()


def test_mcp_transport_requires_token(monkeypatch):
    monkeypatch.setenv("VOICE_API_TOKEN", "s3cret")
    client = TestClient(mcp_sse_server.app)
    assert client.get("/sse").status_code == 401
    assert client.post("/messages/?session_id=x", json={}).status_code == 401


def test_job_ids_are_unguessable():
    store = JobStore()

    async def make():
        j, _ = store.submit("a", "piper_jenny", None)
        return j.id

    jid = asyncio.run(make())
    assert len(jid) >= 20


# ---------------------------------------------------------------- #22 error hygiene


def test_synthesis_errors_do_not_leak_paths(monkeypatch):
    monkeypatch.setattr(
        JobStore, "_run_piper", _fake_run(exc=FileNotFoundError("/opt/models/secret/en.onnx"))
    )
    store = JobStore()

    async def scenario():
        job, _ = store.submit("hello", "piper_jenny", None)
        for _ in range(100):
            if job.status in ("error", "done"):
                break
            await asyncio.sleep(0.02)
        return job

    job = asyncio.run(scenario())
    assert job.status == "error"
    assert "/opt/models" not in (job.error or "")


def test_speak_error_response_is_sanitized(monkeypatch):
    monkeypatch.setattr(JobStore, "_run_piper", _fake_run(exc=RuntimeError("/abs/path/m.onnx")))
    with TestClient(http_server.app) as client:
        r = client.post("/speak", json={"text": "hello", "voice": "piper_jenny"})
        assert r.status_code == 500
        assert "/abs/path" not in r.text


# ---------------------------------------------------------------- #81 catalog / schema


def test_uninstalled_voices_are_not_advertised():
    with TestClient(http_server.app) as client:
        names = {v["short_name"] for v in client.get("/voices").json()}
        assert "piper_jenny" in names  # model file present in the fixture
        assert "piper_ryan" not in names  # advertised statically, absent on disk
        assert "piper_ryan" not in client.get("/healthz").json()["voices"]
        r = client.post("/speak", json={"text": "hi", "voice": "piper_ryan"})
        assert r.status_code == 400 and "/" not in r.json()["detail"]


@pytest.mark.parametrize(
    "args",
    [
        {"text": 123},
        {"text": ""},
        {"text": "hi", "voice": ["x"]},
        {"text": "hi", "rate": "fast"},
        {"text": "hi", "bogus": 1},
        {"text": "x" * (security.MAX_TEXT_CHARS + 1)},
    ],
)
def test_mcp_speak_rejects_invalid_arguments(args):
    out = _json(asyncio.run(mcp_sse_server.call_tool("speak", args)))
    assert out["error"] == "invalid_arguments"
    assert "Traceback" not in str(out) and "has no len" not in str(out)


def test_mcp_two_megabyte_text_is_rejected():
    out = _json(asyncio.run(mcp_sse_server.call_tool("speak", {"text": "a" * 2_000_000})))
    assert out["error"] == "invalid_arguments"


def test_mcp_status_and_stop_validate_job_id():
    assert _json(asyncio.run(mcp_sse_server.call_tool("speak_status", {"job_id": 5})))["error"] == "invalid_arguments"
    assert _json(asyncio.run(mcp_sse_server.call_tool("stop_speaking", {"job_id": ["a"]})))["error"] == "invalid_arguments"


def test_mcp_schema_declares_limits():
    tools = {t.name: t for t in asyncio.run(mcp_sse_server.list_tools())}
    text = tools["speak"].inputSchema["properties"]["text"]
    assert text["maxLength"] == security.MAX_TEXT_CHARS


def test_requirements_pin_mcp_below_2():
    from pathlib import Path

    reqs = (Path(__file__).resolve().parent.parent / "requirements.txt").read_text()
    line = next(l for l in reqs.splitlines() if l.startswith("mcp"))
    assert "<2" in line


# ---------------------------------------------------------------- #119 queue position


def test_queue_position_counts_only_same_engine():
    store = JobStore()
    # Fabricate backlog: three XTTS jobs queued, none for piper.
    for i in range(3):
        store._jobs[f"x{i}"] = jobs_mod.Job(id=f"x{i}", text="t", voice="xtts_female_warm", rate=None, engine="xtts")
    assert store.queued_ahead("piper") == 0
    assert store.queued_ahead("xtts") == 3


# ---------------------------------------------------------------- #280 stop cancels running synthesis


def test_stop_frees_the_worker_so_the_next_utterance_starts_now(monkeypatch):
    import time

    started = {}

    def slow_run(self, job):
        started.setdefault(job.id, time.time())
        # a long "synthesis" that only ends when the cancel flag is raised (or after 8 s)
        end = time.time() + 8
        while time.time() < end:
            if job.cancel.is_set():
                raise jobs_mod.JobCancelled()
            time.sleep(0.02)
        return b"RIFFslow", 22050, 1000

    def fast_run(self, job):
        started.setdefault(job.id, time.time())
        return b"RIFFfast", 22050, 10

    calls = {"n": 0}

    def run(self, job):
        calls["n"] += 1
        return slow_run(self, job) if calls["n"] == 1 else fast_run(self, job)

    monkeypatch.setattr(JobStore, "_run_piper", run)
    store = JobStore()

    async def scenario():
        a, _ = store.submit("first", "piper_jenny", None)
        for _ in range(100):
            if a.status == "synthesizing":
                break
            await asyncio.sleep(0.01)
        b, _ = store.submit("second", "piper_jenny", None)
        await asyncio.sleep(0.2)
        assert b.status == "queued"  # the engine is busy with A
        t0 = time.time()
        store.stop(a.id)
        for _ in range(100):
            if b.status == "done":
                break
            await asyncio.sleep(0.01)
        return a, b, time.time() - t0

    a, b, waited = asyncio.run(scenario())
    assert b.status == "done" and b.wav == b"RIFFfast"
    assert waited < 1.0, f"B waited {waited:.2f}s behind the cancelled synthesis (was: until A's thread ended, ~8 s)"
    assert a.status == "stopped" and a.wav == b""


def test_sentence_splitter_keeps_text_and_cancellation_boundaries():
    assert jobs_mod._sentences("One. Two! Three?") == ["One.", "Two!", "Three?"]
    assert jobs_mod._sentences("no punctuation") == ["no punctuation"]


# ---------------------------------------------------------------- #81 (comment) ETA per engine


@pytest.mark.parametrize("voice, engine", [("piper_jenny", "piper"), ("xtts_female_warm", "xtts")])
def test_speak_status_eta_uses_the_jobs_own_engine_estimate(monkeypatch, voice, engine):
    """speak_status.remaining_ms used the Piper estimate for every job, so an XTTS job
    (estimated four times longer) reported a quarter of its real remaining time."""
    started, release = threading.Event(), threading.Event()

    def run(self, job):
        started.set()
        release.wait(5)
        return b"RIFFfake", 22050, 0

    monkeypatch.setattr(JobStore, "_run_piper", run)
    monkeypatch.setattr(JobStore, "_run_xtts", run)
    monkeypatch.setattr(jobs_mod, "is_available", lambda key: True)  # XTTS is not installed in CI
    monkeypatch.setattr(mcp_sse_server, "JOBS", JobStore())
    text = "word " * 80

    async def scenario():
        sub = _json(await mcp_sse_server.call_tool("speak", {"text": text, "voice": voice}))
        try:
            assert await asyncio.to_thread(started.wait, 5), "the worker never started the job"
            st = _json(await mcp_sse_server.call_tool("speak_status", {"job_id": sub["job_id"]}))
        finally:
            release.set()
        return sub, st

    sub, st = asyncio.run(scenario())
    assert sub["engine"] == engine
    # The engine of a new store is not loaded yet: its first job's estimate includes the load.
    assert sub["estimated_ms"] == jobs_mod.estimate_ms(text, engine, cold=True)
    assert st["status"] == "synthesizing"
    # remaining = the job's own estimate minus the time it has been synthesizing
    assert st["remaining_ms"] + st["elapsed_ms"] == sub["estimated_ms"], st
