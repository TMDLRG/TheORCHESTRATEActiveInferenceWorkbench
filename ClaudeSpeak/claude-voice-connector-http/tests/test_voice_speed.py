"""How fast each voice is, and what the service says about it.

Measured on 18 December 2026 (CPU only, heavily loaded): Piper made 57.8 s of audio in
3.12 s, XTTS-v2 made 67.5 s in 609.5 s (9.0x real time) and its first sentence took 263 s.
The service estimated that XTTS segment at 199 s and gave up on /speak after 300 s.

These tests use fake engines whose "synthesis" advances a fake clock by exactly the
speed they are told to have, so the measured factor, the estimate and the time limit are
checked with no real models and no waiting.  The only real time that passes is the
50 ms of the /speak limit in the tests that need one to run out; those tests do not
assert on how long it took.
"""
from __future__ import annotations

import asyncio
import json
import threading
import time

import pytest
from starlette.testclient import TestClient

import jobs as jobs_mod
import mcp_sse_server
import server as http_server
import voice_catalog
from jobs import Job, JobStore, SpeedTracker

XTTS = "xtts_female_warm"
PIPER = "piper_jenny"
# Speech takes about 65 ms of audio per character (jobs.AUDIO_MS_PER_CHAR).
SECONDS_PER_CHAR = 0.065


class FakeClock:
    """A clock the fake engines move: nothing waits."""

    def __init__(self) -> None:
        self.now = 1000.0

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> None:
        self.now += seconds


def _timed_runner(clock: FakeClock, factor_for):
    """A fake engine: makes ``SECONDS_PER_CHAR`` s of audio per character and takes
    ``factor_for(job)`` times that long, on the fake clock."""

    def run(self, job):
        audio_s = len(job.text) * SECONDS_PER_CHAR
        clock.advance(audio_s * factor_for(job))
        return b"RIFFfake", 22050, int(audio_s * 1000)

    return run


@pytest.fixture
def all_voices_installed(monkeypatch):
    """Every catalog voice counts as installed (XTTS is not installed in CI)."""
    monkeypatch.setattr(voice_catalog, "is_available", lambda key: key in voice_catalog.VOICE_CATALOG)
    monkeypatch.setattr(jobs_mod, "is_available", lambda key: key in voice_catalog.VOICE_CATALOG)


def _store(monkeypatch, piper=0.05, xtts=9.0):
    """A store whose engines run at the given factors (a number, or an iterator of them)."""
    clock = FakeClock()

    def factor(spec):
        if callable(spec):
            return spec
        return (lambda job: next(spec)) if hasattr(spec, "__next__") else (lambda job: spec)

    monkeypatch.setattr(JobStore, "_run_piper", _timed_runner(clock, factor(piper)))
    monkeypatch.setattr(JobStore, "_run_xtts", _timed_runner(clock, factor(xtts)))
    return JobStore(clock=clock), clock


async def _finish(store, text, voice):
    """Submit one job and wait, event-driven, until it is over."""
    job, _ = store.submit(text, voice, None)
    await asyncio.wait_for(job.done_event.wait(), 10)
    return job


def _run(store, items):
    async def go():
        return [await _finish(store, text, voice) for text, voice in items]

    return asyncio.run(go())


LONG = "a" * 200  # 13 s of audio
SEGMENT_997 = "x" * 997  # as long as the XTTS segment measured on 18 December 2026


# ---------------------------------------------------------------- the factor is measured


def test_the_factor_is_the_median_of_the_voices_latest_jobs(monkeypatch, all_voices_installed):
    # The first XTTS job loads the model: its 50x is the load, not the voice.
    store, _ = _store(monkeypatch, xtts=iter([50.0, 3.0, 9.0, 12.0]))
    jobs = _run(store, [(LONG, XTTS)] * 4)
    assert [j.status for j in jobs] == ["done"] * 4
    assert jobs[0].cold and not any(j.cold for j in jobs[1:])
    assert store.speeds.measured_jobs(XTTS) == 3, "the cold job is not a measure"
    assert store.speeds.measured(XTTS) == pytest.approx(9.0)

    # Only the last five count: five quick jobs push the slow ones out.
    store2, _ = _store(monkeypatch, xtts=iter([50.0, 9.0, 9.0, 9.0, 1.0, 1.0, 1.0, 1.0, 1.0]))
    _run(store2, [(LONG, XTTS)] * 9)
    assert store2.speeds.measured_jobs(XTTS) == jobs_mod.SPEED_WINDOW
    assert store2.speeds.measured(XTTS) == pytest.approx(1.0)


def test_the_factor_is_reported_per_voice_and_null_until_measured(monkeypatch, all_voices_installed):
    store, _ = _store(monkeypatch, piper=0.05, xtts=iter([60.0, 8.0, 10.0]))
    monkeypatch.setattr(http_server, "JOBS", store)
    client = TestClient(http_server.app)

    before = {v["short_name"]: v for v in client.get("/voices").json()}
    assert before[XTTS]["realtime_factor"] is None
    assert before[PIPER]["realtime_factor"] is None
    # Not measured yet: the measured defaults decide "slow".
    assert before[XTTS]["expected_realtime_factor"] == 9.0 and before[XTTS]["slow"] is True
    assert before[PIPER]["expected_realtime_factor"] == 0.06 and before[PIPER]["slow"] is False
    assert before[XTTS]["measured_jobs"] == 0

    _run(store, [(LONG, XTTS)] * 3 + [(LONG, PIPER)] * 2)  # the first of each engine is cold

    after = {v["short_name"]: v for v in client.get("/voices").json()}
    assert after[XTTS]["realtime_factor"] == pytest.approx(9.0)  # median of 8 and 10
    assert after[XTTS]["measured_jobs"] == 2 and after[XTTS]["slow"] is True
    assert after[PIPER]["realtime_factor"] == pytest.approx(0.05)
    assert after[PIPER]["slow"] is False
    # The voice that was not used has no number of its own: null, not its engine's.
    assert after["piper_amy"]["realtime_factor"] is None
    assert after["piper_amy"]["expected_realtime_factor"] == pytest.approx(0.05)
    # The rest of the entry is what the list always had (without the model file name).
    assert after[XTTS]["engine"] == "xtts" and "piper_voice" not in after[PIPER]


def test_the_mcp_voice_list_reports_the_same_speeds(monkeypatch, all_voices_installed):
    store, _ = _store(monkeypatch, xtts=iter([60.0, 9.0]))
    monkeypatch.setattr(mcp_sse_server, "JOBS", store)
    _run(store, [(LONG, XTTS)] * 2)

    async def listing():
        result = await mcp_sse_server.call_tool("list_voices", {})
        return json.loads(result[0].text)["voices"]

    voices = {v["short_name"]: v for v in asyncio.run(listing())}
    assert voices[XTTS]["realtime_factor"] == pytest.approx(9.0) and voices[XTTS]["slow"] is True
    assert voices[PIPER]["realtime_factor"] is None and voices[PIPER]["slow"] is False


@pytest.mark.parametrize("factor, slow", [(0.05, False), (0.8, False), (0.81, True), (1.0, True), (9.0, True)])
def test_slow_means_the_voice_cannot_keep_up_with_playback(factor, slow):
    tracker = SpeedTracker()
    assert tracker.record("v", "piper", synth_s=10 * factor, audio_s=10.0)
    report = tracker.report("v", "piper")
    assert report["realtime_factor"] == pytest.approx(factor)
    assert report["slow"] is slow


def test_what_is_not_a_measure_is_not_recorded(monkeypatch, all_voices_installed):
    tracker = SpeedTracker()
    assert not tracker.record("v", "piper", synth_s=0.3, audio_s=0.5), "a word or two: mostly overhead"
    assert not tracker.record("v", "piper", synth_s=1.0, audio_s=0.0)
    assert tracker.measured("v") is None

    # A stopped job and a failed one gain no sample (the engine is loaded by then).
    store, _clock = _store(monkeypatch)
    started, gate = threading.Event(), threading.Event()

    def stuck(self, job):
        started.set()
        gate.wait(5)
        return b"RIFF", 22050, 13_000

    def broken(self, job):
        raise RuntimeError("/abs/path/model.onnx exploded")

    async def go():
        await _finish(store, LONG, PIPER)  # loads the engine; cold, so not measured either
        monkeypatch.setattr(JobStore, "_run_piper", stuck)
        stopped, _ = store.submit(LONG, PIPER, None)
        assert await asyncio.to_thread(started.wait, 5), "the worker never started the job"
        store.stop(stopped.id)
        gate.set()
        await asyncio.wait_for(stopped.done_event.wait(), 10)
        monkeypatch.setattr(JobStore, "_run_piper", broken)
        failed = await _finish(store, LONG, PIPER)
        return stopped, failed

    stopped, failed = asyncio.run(go())
    assert (stopped.status, failed.status) == ("stopped", "error")
    assert store.speeds.measured_jobs(PIPER) == 0


def test_an_unmeasured_voice_borrows_its_engines_median(monkeypatch, all_voices_installed):
    store, _ = _store(monkeypatch, piper=0.02)
    _run(store, [(LONG, "piper_amy")] * 3)  # the first is cold
    assert store.speeds.measured("piper_ryan") is None
    assert store.speeds.expected("piper_ryan", "piper") == pytest.approx(0.02)
    # An XTTS voice never borrows from Piper.
    assert store.speeds.expected(XTTS, "xtts") == 9.0


def test_the_fastest_voice_is_named_from_the_measurements(monkeypatch, all_voices_installed):
    per_voice = {"piper_amy": 0.01, "piper_lessac": 0.04}
    store, _ = _store(monkeypatch, piper=lambda job: per_voice[job.voice])
    assert store.fastest_voice() == "piper_jenny", "all unmeasured Piper voices tie at the default: the first"
    _run(store, [(LONG, "piper_amy")] * 2 + [(LONG, "piper_lessac")] * 2)  # the first job is cold
    assert store.fastest_voice() == "piper_amy"
    assert store.speeds.expected(XTTS, "xtts") > store.speeds.expected("piper_amy", "piper")


# ---------------------------------------------------------------- the estimate follows it


def test_the_estimate_is_no_longer_a_third_of_reality():
    """18 December 2026: 997 characters of XTTS took 609.5 s; the service said 199 s."""
    text = "x" * 997
    xtts_ms = jobs_mod.estimate_ms(text, "xtts")
    assert 0.9 * 609_500 <= xtts_ms <= 1.1 * 609_500, xtts_ms
    # Piper: 964 characters took 3.12 s.
    piper_ms = jobs_mod.estimate_ms("x" * 964, "piper")
    assert 3_120 / 1.5 <= piper_ms <= 3_120 * 1.5, piper_ms


def test_the_estimate_uses_the_measured_factor_not_a_constant(monkeypatch, all_voices_installed):
    store, _ = _store(monkeypatch, xtts=iter([60.0, 3.0, 3.0, 3.0]))
    default = store.estimate_for(SEGMENT_997, XTTS, "xtts")
    assert default == jobs_mod.estimate_ms(SEGMENT_997, "xtts", factor=9.0)

    async def go():
        for _ in range(4):
            await _finish(store, LONG, XTTS)
        job, _ = store.submit(SEGMENT_997, XTTS, None)
        store.stop(job.id)
        return job

    job = asyncio.run(go())
    assert store.speeds.measured(XTTS) == pytest.approx(3.0)
    measured = store.estimate_for(SEGMENT_997, XTTS, "xtts")
    assert measured == jobs_mod.estimate_ms(SEGMENT_997, "xtts", factor=3.0)
    assert measured == pytest.approx(default / 3, rel=0.001)
    # A job's own estimate is made from the voice's measured speed (the model is loaded now).
    assert job.estimated_ms == measured


def test_a_job_estimate_has_the_model_load_only_while_the_engine_is_not_loaded(monkeypatch, all_voices_installed):
    store, _ = _store(monkeypatch)
    sentence = "Hello there, how are you today?"
    warm = jobs_mod.estimate_ms(sentence, "xtts")

    async def go():
        first, _ = store.submit(sentence, XTTS, None)
        second, _ = store.submit(sentence, XTTS, None)  # behind the first: the load is the first's
        await asyncio.wait_for(second.done_event.wait(), 10)
        third = await _finish(store, sentence, XTTS)
        return first, second, third

    first, second, third = asyncio.run(go())
    assert first.estimated_ms == warm + jobs_mod.COLD_LOAD_MS["xtts"]
    assert first.estimated_ms >= 263_000, "a cold short sentence took 263 s on 18 December 2026"
    assert second.estimated_ms == warm
    # By now the voice has its own measured factor (float rounding apart, the same 9.0).
    assert third.estimated_ms == pytest.approx(warm, abs=2)


def test_the_eta_counts_the_jobs_ahead_of_a_queued_job():
    store = JobStore()
    now = 5000.0
    running = Job(id="a", text="", voice=XTTS, rate=None, engine="xtts", status="synthesizing",
                  started_at=now - 40, estimated_ms=100_000)
    waiting = Job(id="b", text="", voice=XTTS, rate=None, engine="xtts", status="queued", estimated_ms=30_000)
    third = Job(id="c", text="", voice=XTTS, rate=None, engine="xtts", status="queued", estimated_ms=10_000)
    other_engine = Job(id="p", text="", voice=PIPER, rate=None, engine="piper", status="synthesizing",
                       started_at=now, estimated_ms=999_000)
    for job in (other_engine, running, waiting, third):
        store._jobs[job.id] = job
    assert store.eta_ms(running, now=now) == 60_000
    assert store.eta_ms(waiting, now=now) == 60_000 + 30_000
    assert store.eta_ms(third, now=now) == 60_000 + 30_000 + 10_000, "Piper's job is not in XTTS's way"
    # Past its estimate it is 0, not negative; a finished job has nothing left.
    assert store.eta_ms(running, now=now + 500) == 0
    running.status = "done"
    assert store.eta_ms(running, now=now) == 0


def test_job_status_and_speak_status_carry_the_services_estimate(monkeypatch, all_voices_installed):
    store = JobStore()
    monkeypatch.setattr(http_server, "JOBS", store)
    monkeypatch.setattr(mcp_sse_server, "JOBS", store)
    ahead = Job(id="a" * 22, text="", voice=XTTS, rate=None, engine="xtts", status="synthesizing",
                started_at=time.time(), estimated_ms=100_000)
    queued = Job(id="b" * 22, text="", voice=XTTS, rate=None, engine="xtts", status="queued", estimated_ms=30_000)
    store._jobs[ahead.id] = ahead
    store._jobs[queued.id] = queued

    body = TestClient(http_server.app).get(f"/voice/status/{queued.id}").json()
    assert body["status"] == "queued" and body["estimated_ms"] == 30_000
    # What is left of the job ahead of it, plus its own: more than its own alone.
    assert 30_000 < body["remaining_ms"] <= 130_000

    async def poll():
        result = await mcp_sse_server.call_tool("speak_status", {"job_id": queued.id})
        return json.loads(result[0].text)

    assert 30_000 < asyncio.run(poll())["remaining_ms"] <= 130_000
    done = TestClient(http_server.app).get(f"/voice/status/{ahead.id}").json()
    assert done["remaining_ms"] <= 100_000


# ---------------------------------------------------------------- /speak waits as long as the job needs


@pytest.fixture
def speak_env(monkeypatch):
    for name in (jobs_mod.SPEAK_TIMEOUT_MIN_ENV, jobs_mod.SPEAK_TIMEOUT_MAX_ENV):
        monkeypatch.delenv(name, raising=False)
    return monkeypatch


def test_the_speak_limit_follows_the_estimate_between_a_floor_and_a_ceiling(speak_env):
    limit = jobs_mod.speak_timeout_s
    # Piper: the estimate is a few seconds: the floor (150 s, the old Piper limit) holds.
    assert limit(jobs_mod.estimate_ms("x" * 964, "piper")) == 150
    # The XTTS segment of 997 characters took 609.5 s: the old flat 300 s was far too little.
    segment_eta = jobs_mod.estimate_ms("x" * 997, "xtts")
    assert limit(segment_eta) == pytest.approx(2 * segment_eta / 1000 + 30)
    assert limit(segment_eta) > 609.5 * 1.5
    # The cold first sentence (263 s measured) fits with room to spare.
    cold = jobs_mod.estimate_ms("Hello there, how are you today?", "xtts", cold=True)
    assert limit(cold) > 263 * 1.5
    # The ceiling: a text of 16,000 characters would otherwise be waited for for hours.
    assert limit(jobs_mod.estimate_ms("x" * 16_000, "xtts")) == 1800


def test_the_speak_limits_are_set_by_environment_variables(speak_env):
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MIN_S", "20")
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MAX_S", "90")
    assert jobs_mod.speak_timeout_s(1_000) == 32  # 2 x 1 s + 30 s
    assert jobs_mod.speak_timeout_s(5_000) == 40
    assert jobs_mod.speak_timeout_s(10_000_000) == 90
    assert jobs_mod.speak_timeout_s(0) == 30
    # A ceiling below the floor cannot shorten the floor; nonsense falls back to the default.
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MAX_S", "5")
    assert jobs_mod.speak_timeout_bounds() == (20, 20)
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MIN_S", "soon")
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MAX_S", "-3")
    assert jobs_mod.speak_timeout_bounds() == (150, 1800)


def test_speak_waits_for_the_limit_of_the_voices_own_estimate(monkeypatch, all_voices_installed, speak_env):
    """The handler hands the job's estimate to the limit: an XTTS job gets a longer wait than a Piper one."""
    store = JobStore()
    gate = threading.Event()
    asked: list[int] = []

    def held(self, job):
        gate.wait(5)
        return b"RIFF", 22050, 1000

    monkeypatch.setattr(JobStore, "_run_piper", held)
    monkeypatch.setattr(JobStore, "_run_xtts", held)
    monkeypatch.setattr(http_server, "JOBS", store)
    monkeypatch.setattr(http_server, "speak_timeout_s", lambda eta_ms: asked.append(eta_ms) or 0.05)
    with TestClient(http_server.app) as client:
        try:
            for voice in (PIPER, XTTS):
                r = client.post("/speak", json={"text": SEGMENT_997, "voice": voice})
                assert r.status_code == 504
        finally:
            gate.set()
    assert asked[0] == jobs_mod.estimate_ms(SEGMENT_997, "piper", cold=True)
    assert asked[1] == jobs_mod.estimate_ms(SEGMENT_997, "xtts", cold=True)
    assert asked[1] > 50 * asked[0]


def test_a_speak_that_ran_out_of_time_says_what_limit_and_what_to_do(monkeypatch, all_voices_installed, speak_env):
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MIN_S", "0.05")
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MAX_S", "0.05")
    store = JobStore()
    gate = threading.Event()

    def held(self, job):
        gate.wait(5)
        return b"RIFF", 22050, 1000

    monkeypatch.setattr(JobStore, "_run_xtts", held)
    monkeypatch.setattr(http_server, "JOBS", store)
    with TestClient(http_server.app) as client:
        try:
            r = client.post("/speak", json={"text": SEGMENT_997, "voice": XTTS})
            body = r.json()
            assert r.status_code == 504
            message = body["detail"]
            assert isinstance(message, str)
            assert f"The voice {XTTS} did not finish within 0.05 s" in message
            assert "stopped it" in message
            # What the service expected, and what to do about it.
            assert "about 9x as long as the speech it makes" in message
            assert "use a faster voice (piper_jenny)" in message
            assert "send a shorter text" in message
            assert "VOICE_SPEAK_TIMEOUT_MAX_S" in message
            assert body["error"] == "synthesis_timed_out"
            assert body["limit_s"] == 0.05 and body["voice"] == XTTS and body["engine"] == "xtts"
            assert body["estimated_s"] == pytest.approx(jobs_mod.estimate_ms(SEGMENT_997, "xtts", cold=True) / 1000, abs=0.01)
            assert body["faster_voice"] == "piper_jenny"
            # The job was stopped: nobody is waiting for it, and it must not keep the engine busy.
            [job] = store._jobs.values()
            assert job.status == "stopped"
        finally:
            gate.set()


def test_the_timeout_message_does_not_offer_a_voice_that_is_not_faster(monkeypatch, all_voices_installed, speak_env):
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MIN_S", "0.05")
    speak_env.setenv("VOICE_SPEAK_TIMEOUT_MAX_S", "0.05")
    store = JobStore()
    gate = threading.Event()

    def held(self, job):
        gate.wait(5)
        return b"RIFF", 22050, 1000

    monkeypatch.setattr(JobStore, "_run_piper", held)
    monkeypatch.setattr(http_server, "JOBS", store)
    with TestClient(http_server.app) as client:
        try:
            body = client.post("/speak", json={"text": "Hello there.", "voice": PIPER}).json()
        finally:
            gate.set()
    # piper_jenny is itself the fastest voice here: nothing better to suggest.
    assert body["faster_voice"] is None
    assert "use a faster voice" not in body["detail"]
    assert "send a shorter text" in body["detail"]


def test_a_speak_that_finishes_in_time_returns_the_audio(monkeypatch, all_voices_installed, speak_env):
    store, _ = _store(monkeypatch, xtts=9.0)
    monkeypatch.setattr(http_server, "JOBS", store)
    with TestClient(http_server.app) as client:
        r = client.post("/speak", json={"text": LONG, "voice": XTTS})
    assert r.status_code == 200 and r.content == b"RIFFfake"
    assert r.headers["x-engine"] == "xtts" and r.headers["x-voice"] == XTTS
    assert r.headers["x-duration-ms"] == str(int(len(LONG) * SECONDS_PER_CHAR * 1000))
