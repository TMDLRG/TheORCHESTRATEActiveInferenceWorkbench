"""Shared job queue + dual-engine dispatch for the `voice` service.

Phase B of LIBRECHAT_EXTENSIONS_PLAN.md + the user's addendum (both Piper TTS
and Coqui XTTS supported, >=5 voices available).

Architecture:
- One in-memory queue, one worker per engine so Piper (fast) doesn't sit
  behind a 20s XTTS synthesis.
- Rate limit: MAX_INFLIGHT + MAX_QUEUED across the whole service.
- `audio_url()` (used in speak_status and HTTP once status is `done`) points at
  `http://host.docker.internal:7712/voice/play/{id}.wav` for LibreChat on Docker Desktop;
  browsers rewrite to localhost in the autoplay shim.
- Jobs retain WAV for 5 min then GC.
- Speed: after every finished job the service records how long the synthesis took
  against how long the audio plays (``SpeedTracker``); ``/voices`` reports that as
  ``realtime_factor`` and ``slow``, and the job's time estimate uses it.
"""
from __future__ import annotations

import asyncio
import io
import logging
import os
import re
import secrets
import statistics
import threading
import time
import uuid
import wave
from collections import deque
from dataclasses import dataclass, field
from typing import Callable, Literal, Optional

from voice_catalog import VOICE_CATALOG, available_catalog, canonicalize, is_available

log = logging.getLogger("voice.jobs")

JobStatus = Literal["queued", "synthesizing", "done", "error", "stopped"]

JOB_TTL_SECONDS = 300
MAX_INFLIGHT = 2  # one piper + one xtts can run concurrently
MAX_QUEUED = 8

# Warm-up: the voice loaded and the text synthesized once when the service starts.
WARMUP_VOICE = "piper_jenny"
WARMUP_TEXT = "Ready."

# ---- How fast each engine is, and what the time estimates are built from ---------------
#
# MEASURED DEFAULTS, 18 December 2026, one run each on the project's development machine
# (CPU only, heavily loaded; written up in RUN_LOCAL.md "How fast is a voice" and OPS.md
# section 3).  They are what the service assumes for a voice it has not yet timed itself;
# once a voice has finished jobs, its own measured median replaces them (SpeedTracker).
#
#   Piper   a 964-character segment: 57.8 s of audio in 3.12 s  -> 0.054 x the audio time
#   XTTS-v2 a 997-character segment: 67.5 s of audio in 609.5 s -> 9.0 x the audio time
#           warm short sentences: 4.7-5.8 s of audio in 17.3-19.3 s (3.3-3.7 x)
#           first (cold) short sentence: 263 s, the model load included
#   Speech came to about 60-68 ms of audio per character in those runs.
#
# These are numbers for that machine on that day, not properties of the engines: a faster
# CPU or a GPU changes them, and the service measures its own instead as it goes.
AUDIO_MS_PER_CHAR = 65
DEFAULT_REALTIME_FACTOR = {"piper": 0.06, "xtts": 9.0}
# The one-off cost of loading an engine's model, added to the first job's estimate:
# Piper about 4.5 s (see warm_up); XTTS about 245 s (263 s cold minus about 18 s warm).
COLD_LOAD_MS = {"piper": 5_000, "xtts": 250_000}
MIN_ESTIMATE_MS = 500
# A voice is "slow" when synthesis takes more than this share of the audio's own duration:
# the next segment is then not ready when the current one ends.
SLOW_FACTOR = 0.8
# The measured factor is the median of this many latest jobs of the voice.
SPEED_WINDOW = 5
# A job whose audio is shorter says more about the per-call overhead than about the voice.
MIN_MEASURED_AUDIO_S = 1.0

# ---- How long /speak waits ------------------------------------------------------------
# The wait follows the job's estimate (twice it, plus a margin), between a floor and a
# ceiling; both can be set in seconds with these environment variables.  The floor is the
# old Piper limit (600 polls of 0.25 s); the old XTTS limit was a flat 300 s, which a cold
# start (263 s measured) nearly used up.
SPEAK_TIMEOUT_MIN_ENV = "VOICE_SPEAK_TIMEOUT_MIN_S"
SPEAK_TIMEOUT_MAX_ENV = "VOICE_SPEAK_TIMEOUT_MAX_S"
DEFAULT_SPEAK_TIMEOUT_MIN_S = 150.0
DEFAULT_SPEAK_TIMEOUT_MAX_S = 1800.0
SPEAK_TIMEOUT_SLACK = 2.0
SPEAK_TIMEOUT_MARGIN_S = 30.0


@dataclass
class Job:
    id: str
    text: str
    voice: str
    rate: Optional[str]
    engine: Literal["piper", "xtts"] = "piper"
    status: JobStatus = "queued"
    wav: bytes = b""
    duration_ms: int = 0
    sample_rate: int = 0
    queued_at: float = field(default_factory=time.time)
    started_at: Optional[float] = None
    finished_at: Optional[float] = None
    error: Optional[str] = None
    # This job's own synthesis estimate (its engine's), fixed at submit time: the
    # speak response and speak_status's remaining_ms both use it (#81).
    estimated_ms: int = 0
    # True when the engine's model was not loaded yet as the job started: such a job's
    # time includes the load, so it is not a measure of the voice's speed.
    cold: bool = False
    # Set by stop(): synthesis threads poll it between sentences (#280).
    cancel: threading.Event = field(default_factory=threading.Event, repr=False)
    stop_event: Optional[asyncio.Event] = field(default=None, repr=False)
    # Set when the job is over (done, error or stopped): /speak waits on it.
    done_event: asyncio.Event = field(default_factory=asyncio.Event, repr=False)


class JobCancelled(Exception):
    """Raised inside a synthesis thread when its job was stopped."""


def _pcm_to_wav(pcm: bytes, sample_rate: int) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sample_rate)
        w.writeframes(pcm)
    return buf.getvalue()


def _float_to_pcm16(samples) -> bytes:
    import numpy as np
    arr = np.asarray(samples, dtype=np.float32)
    if arr.ndim > 1:
        arr = arr.reshape(-1)
    clipped = (arr * 32767.0).clip(-32768, 32767).astype(np.int16)
    return clipped.tobytes()


_SENTENCE_SPLIT = re.compile(r"(?<=[.!?])\s+")


def _sentences(text: str) -> list[str]:
    """Split on sentence ends; never returns an empty list for non-empty text."""
    parts = [p.strip() for p in _SENTENCE_SPLIT.split(text) if p.strip()]
    return parts or [text.strip()]


class SpeedTracker:
    """How fast each voice is, measured: synthesis time / audio duration, as the median
    of the voice's last ``SPEED_WINDOW`` finished jobs (kept in memory).

    A factor of 0.05 means 1 s of audio took 0.05 s to make (20x faster than real
    time); 9.0 means 9 s of waiting for each second of speech.  A voice with no job of
    its own yet falls back to its engine's median, then to the measured defaults above."""

    def __init__(self, window: int = SPEED_WINDOW) -> None:
        self._window = max(1, window)
        self._by_voice: dict[str, deque[float]] = {}
        self._by_engine: dict[str, deque[float]] = {}

    def record(self, voice: str, engine: str, synth_s: float, audio_s: float) -> bool:
        """Add one finished job; False when it is too short to say anything."""
        if audio_s < MIN_MEASURED_AUDIO_S or synth_s < 0:
            return False
        ratio = synth_s / audio_s
        for table, key in ((self._by_voice, voice), (self._by_engine, engine)):
            table.setdefault(key, deque(maxlen=self._window)).append(ratio)
        return True

    def measured(self, voice: str) -> Optional[float]:
        samples = self._by_voice.get(voice)
        return statistics.median(samples) if samples else None

    def measured_jobs(self, voice: str) -> int:
        return len(self._by_voice.get(voice, ()))

    def expected(self, voice: str, engine: str) -> float:
        """The factor the estimates use: the voice's own, else its engine's, else the default."""
        own = self.measured(voice)
        if own is not None:
            return own
        samples = self._by_engine.get(engine)
        if samples:
            return statistics.median(samples)
        return DEFAULT_REALTIME_FACTOR[engine]

    def report(self, voice: str, engine: str) -> dict:
        """The fields ``/voices`` adds to a voice: ``realtime_factor`` is null until the
        voice has been measured; ``slow`` follows the factor the estimates use."""
        measured = self.measured(voice)
        expected = self.expected(voice, engine)
        return {
            "realtime_factor": None if measured is None else round(measured, 3),
            "expected_realtime_factor": round(expected, 3),
            "measured_jobs": self.measured_jobs(voice),
            "slow": expected > SLOW_FACTOR,
        }


def _env_seconds(name: str, default: float) -> float:
    """A positive number of seconds from the environment; anything else is the default."""
    try:
        value = float(os.environ.get(name, "").strip())
    except ValueError:
        return default
    return value if value > 0 else default


def speak_timeout_bounds() -> tuple[float, float]:
    """The floor and the ceiling, in seconds, of how long ``/speak`` waits."""
    floor = _env_seconds(SPEAK_TIMEOUT_MIN_ENV, DEFAULT_SPEAK_TIMEOUT_MIN_S)
    return floor, max(floor, _env_seconds(SPEAK_TIMEOUT_MAX_ENV, DEFAULT_SPEAK_TIMEOUT_MAX_S))


def speak_timeout_s(eta_ms: int) -> float:
    """How long ``/speak`` waits for a job whose estimated time (queue included) is ``eta_ms``:
    twice the estimate plus a margin, but never less than the floor or more than the ceiling
    (``VOICE_SPEAK_TIMEOUT_MIN_S`` / ``VOICE_SPEAK_TIMEOUT_MAX_S``)."""
    floor, ceiling = speak_timeout_bounds()
    wanted = (eta_ms / 1000.0) * SPEAK_TIMEOUT_SLACK + SPEAK_TIMEOUT_MARGIN_S
    return min(ceiling, max(floor, wanted))


class JobStore:
    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        # `clock` times the syntheses (tests pass a fake one); job timestamps use time.time().
        self._clock = clock
        # Engines whose model is loaded in this process (a job finished, or a load ran).
        self._loaded: set[str] = set()
        self.speeds = SpeedTracker()
        self._jobs: dict[str, Job] = {}
        self._queues: dict[str, asyncio.Queue[str]] = {
            "piper": asyncio.Queue(),
            "xtts": asyncio.Queue(),
        }
        self._workers: dict[str, Optional[asyncio.Task]] = {"piper": None, "xtts": None}
        self._gc: Optional[asyncio.Task] = None
        self._piper = None
        self._xtts = None
        # The warm-up thread and a job's worker thread may ask for the engine at the
        # same time: one engine (and so one model cache) per store.
        self._engine_lock = threading.Lock()
        # cold -> warming -> warm | failed | skipped (see warm_up).
        self.warm_state = "cold"

    # ---- lazy engine loaders ----

    def _piper_lazy(self):
        with self._engine_lock:
            if self._piper is None:
                from claude_voice_connector.config import ConnectorConfig
                from claude_voice_connector.piper_tts import PiperTTS
                self._piper = PiperTTS(ConnectorConfig())
            return self._piper

    def warm_up(self, voice: str = WARMUP_VOICE) -> str:
        """Load ``voice``'s Piper model and synthesize one word, so that the first
        request does not pay for it.  Returns the new ``warm_state``.

        Measured on the workshop machine: the first short sentence after a start took
        5-7 s (about 4.5 s to load the ONNX model, then the first inference), the next
        ones 0.3 s.  Blocking: run it on a worker thread.  It never raises: if it fails,
        the service stays cold and the first request loads the model, as before."""
        key = canonicalize(voice)
        entry = VOICE_CATALOG.get(key)
        if entry is None or entry["engine"] != "piper" or not is_available(key):
            self.warm_state = "skipped"
            return self.warm_state
        self.warm_state = "warming"
        try:
            tts = self._piper_lazy()
            for _chunk in tts.iter_pcm_sync(WARMUP_TEXT, voice=entry["piper_voice"]):
                pass
            self._loaded.add("piper")
            self.warm_state = "warm"
        except Exception as exc:  # noqa: BLE001
            log.warning("voice warm-up failed: %s", exc)
            self.warm_state = "failed"
        return self.warm_state

    def _xtts_lazy(self):
        if self._xtts is None:
            # Heavy import — only load when an XTTS job actually runs.
            from TTS.api import TTS
            self._xtts = TTS(
                model_name="tts_models/multilingual/multi-dataset/xtts_v2",
                progress_bar=False,
                gpu=False,
            )
            self._loaded.add("xtts")
        return self._xtts

    def _ensure_background(self) -> None:
        loop = asyncio.get_event_loop()
        for engine in ("piper", "xtts"):
            w = self._workers[engine]
            if w is None or w.done():
                self._workers[engine] = loop.create_task(self._worker_loop(engine))
        if self._gc is None or self._gc.done():
            self._gc = loop.create_task(self._gc_loop())

    # ---- worker loops ----

    async def _worker_loop(self, engine: str) -> None:
        q = self._queues[engine]
        while True:
            try:
                job_id = await q.get()
            except asyncio.CancelledError:
                return
            job = self._jobs.get(job_id)
            if job is None or job.status == "stopped":
                if job is not None:
                    job.text = ""
                continue
            job.cold = job.engine not in self._loaded
            job.status = "synthesizing"
            job.started_at = time.time()
            try:
                t0 = self._clock()
                runner = self._run_piper if job.engine == "piper" else self._run_xtts
                work = asyncio.ensure_future(asyncio.to_thread(runner, job))
                if job.stop_event is None:
                    job.stop_event = asyncio.Event()
                stopper = asyncio.ensure_future(job.stop_event.wait())
                done, _pending = await asyncio.wait({work, stopper}, return_when=asyncio.FIRST_COMPLETED)
                if work not in done:
                    # stop_speaking arrived while the engine was busy: do NOT wait for the
                    # thread (it exits at its next sentence boundary); free the worker so
                    # the next queued utterance starts now (#280).
                    work.add_done_callback(lambda f: f.exception() if not f.cancelled() else None)
                    job.finished_at = time.time()
                    job.text = ""
                    continue
                stopper.cancel()
                wav, sr, dur_ms = work.result()
                synth_s = self._clock() - t0
                # stop_speaking may have run while the engine was busy: a
                # stopped job must stay stopped and must never gain audio (#46).
                if job.status == "synthesizing":
                    job.wav = wav
                    job.sample_rate = sr
                    job.duration_ms = dur_ms
                    job.status = "done"
                    self._loaded.add(job.engine)
                    # A job that had to load the model took longer than the voice does.
                    if not job.cold:
                        self.speeds.record(job.voice, job.engine, synth_s, dur_ms / 1000.0)
            except Exception as exc:  # noqa: BLE001
                # Never surface raw exception text (absolute model paths, ...).
                log.warning("synthesis failed for job %s: %s", job.id, exc)
                if job.status == "synthesizing":
                    job.status = "error"
                    job.error = "synthesis failed"
            finally:
                job.finished_at = time.time()
                job.text = ""  # narration is not retained once the job is over
                job.done_event.set()

    def _run_piper(self, job: Job) -> tuple[bytes, int, int]:
        entry = VOICE_CATALOG[job.voice]
        tts = self._piper_lazy()
        piper_voice = entry["piper_voice"]
        parts: list[bytes] = []
        for chunk in tts.iter_pcm_sync(job.text, voice=piper_voice, rate=job.rate):
            if job.cancel.is_set():
                raise JobCancelled()
            parts.append(chunk)
        pcm = b"".join(parts)
        sr = tts.get_sample_rate(piper_voice)
        dur_ms = int(1000 * (len(pcm) / 2) / max(sr, 1)) if pcm else 0
        return _pcm_to_wav(pcm, sr), sr, dur_ms

    def _run_xtts(self, job: Job) -> tuple[bytes, int, int]:
        entry = VOICE_CATALOG[job.voice]
        tts = self._xtts_lazy()
        # XTTS has no streaming hook: synthesize sentence by sentence so a stop is
        # honoured at the next boundary instead of after the whole text (#280).
        pcm_parts: list[bytes] = []
        for sentence in _sentences(job.text):
            if job.cancel.is_set():
                raise JobCancelled()
            samples = tts.tts(
                text=sentence,
                speaker=entry.get("xtts_speaker", "Claribel Dervla"),
                language=entry.get("xtts_language", "en"),
            )
            pcm_parts.append(_float_to_pcm16(samples))
        sr = tts.synthesizer.output_sample_rate
        pcm = b"".join(pcm_parts)
        dur_ms = int(1000 * (len(pcm) / 2) / max(sr, 1)) if pcm else 0
        return _pcm_to_wav(pcm, sr), sr, dur_ms

    async def _gc_loop(self) -> None:
        while True:
            try:
                await asyncio.sleep(60)
            except asyncio.CancelledError:
                return
            cutoff = time.time() - JOB_TTL_SECONDS
            stale = [jid for jid, j in self._jobs.items() if j.finished_at and j.finished_at < cutoff]
            for jid in stale:
                self._jobs.pop(jid, None)

    # ---- public API ----

    def queue_depth(self) -> tuple[int, int]:
        queued = sum(1 for j in self._jobs.values() if j.status == "queued")
        inflight = sum(1 for j in self._jobs.values() if j.status == "synthesizing")
        return queued, inflight

    def submit(self, text: str, voice: str, rate: Optional[str]) -> Optional[tuple[Job, int]]:
        key = canonicalize(voice)
        if key not in VOICE_CATALOG:
            raise ValueError(f"unknown voice: {voice}")
        if not is_available(key):
            raise ValueError(f"voice not installed on this server: {key}")
        queued, inflight = self.queue_depth()
        if queued + inflight >= MAX_INFLIGHT + MAX_QUEUED:
            return None
        self._ensure_background()
        engine = VOICE_CATALOG[key]["engine"]
        queued = self.queued_ahead(engine)
        # The first job of an engine that is not loaded yet pays for the load; a job
        # queued behind it does not.
        busy = any(j.engine == engine and j.status in ("queued", "synthesizing") for j in self._jobs.values())
        job = Job(
            id=secrets.token_urlsafe(16),  # unguessable: the play URL is a capability
            text=text,
            voice=key,
            rate=rate,
            engine=engine,
            estimated_ms=self.estimate_for(text, key, engine, cold=engine not in self._loaded and not busy),
        )
        job.stop_event = asyncio.Event()
        self._jobs[job.id] = job
        self._queues[engine].put_nowait(job.id)
        return job, queued

    def status(self, job_id: str) -> Optional[Job]:
        return self._jobs.get(job_id)

    def stop(self, job_id: Optional[str]) -> list[str]:
        stopped = []
        for jid, job in list(self._jobs.items()):
            if job_id is None or jid == job_id:
                if job.status in ("queued", "synthesizing"):
                    job.status = "stopped"
                    if job.finished_at is None:
                        job.finished_at = time.time()
                    job.text = ""
                    job.cancel.set()
                    if job.stop_event is not None:
                        job.stop_event.set()
                    job.done_event.set()
                    stopped.append(jid)
        return stopped

    # ---- time estimates ----

    def estimate_for(self, text: str, voice: str, engine: str, cold: bool = False) -> int:
        """Estimated synthesis time of ``text`` with ``voice``, from the voice's measured speed."""
        return estimate_ms(text, engine, factor=self.speeds.expected(voice, engine), cold=cold)

    def eta_ms(self, job: "Job", now: Optional[float] = None) -> int:
        """The service's own estimate of the time until ``job`` is done: what is left of
        its estimate while it synthesizes; while it is queued, what is left of the jobs of
        its engine ahead of it, plus its own.  0 once it is over."""
        now = time.time() if now is None else now

        def left(j: "Job") -> int:
            started = j.started_at if j.started_at is not None else now
            return max(0, j.estimated_ms - int((now - started) * 1000))

        if job.status == "synthesizing":
            return left(job)
        if job.status != "queued":
            return 0
        ahead = 0
        for other in self._jobs.values():  # insertion order = queue order
            if other is job:
                break
            if other.engine != job.engine:
                continue
            if other.status == "synthesizing":
                ahead += left(other)
            elif other.status == "queued":
                ahead += other.estimated_ms
        return ahead + job.estimated_ms

    def fastest_voice(self) -> Optional[str]:
        """The installed voice with the lowest expected factor (the first of equals)."""
        best: Optional[tuple[float, str]] = None
        for key, entry in available_catalog().items():
            factor = self.speeds.expected(key, entry["engine"])
            if best is None or factor < best[0]:
                best = (factor, key)
        return best[1] if best else None

    def voice_listing(self) -> list[dict]:
        """The installed voices as ``/voices`` and the MCP ``list_voices`` report them, each
        with its measured speed (``realtime_factor``, null until measured) and ``slow``."""
        return [
            {
                "short_name": key,
                **{k: v for k, v in entry.items() if k != "piper_voice"},
                **self.speeds.report(key, entry["engine"]),
            }
            for key, entry in available_catalog().items()
        ]

    def queue_position(self, job: "Job") -> int:
        """1-based position among *queued* jobs of the same engine (#119)."""
        ahead = sum(
            1
            for j in self._jobs.values()
            if j.engine == job.engine and j.status == "queued" and j.queued_at <= job.queued_at
        )
        return max(ahead, 1)

    def queued_ahead(self, engine: str) -> int:
        """How many jobs of ``engine`` are waiting right now (per-engine, #119)."""
        return sum(1 for j in self._jobs.values() if j.engine == engine and j.status == "queued")

    def list_queue(self, include_private: bool = False) -> list[dict]:
        """Queue snapshot.  Job ids and narration text are only disclosed when
        ``include_private`` (authenticated callers); otherwise entries carry
        engine/voice/status/position only (#22)."""
        pos = {"piper": 0, "xtts": 0}
        out: list[dict] = []
        for jid, job in self._jobs.items():
            p: Optional[int] = None
            if job.status == "queued":
                pos[job.engine] += 1
                p = pos[job.engine]
            entry = {"engine": job.engine, "voice": job.voice, "position": p, "status": job.status}
            if include_private:
                entry["job_id"] = jid
                entry["text_head"] = job.text[:80]
            out.append(entry)
        return out


JOBS = JobStore()


def estimate_ms(text: str, engine: str, factor: Optional[float] = None, cold: bool = False) -> int:
    """Estimated synthesis time of ``text``: the audio it will make (about
    ``AUDIO_MS_PER_CHAR`` ms a character) times ``factor``, the voice's synthesis time per
    second of audio (default: ``engine``'s measured default), plus the model's load time
    when ``cold``.

    ``engine`` has no default: a Piper default once reported XTTS jobs at a quarter of
    their time (#81), and a flat guess for XTTS at a third of it (997 characters: 199 s
    estimated, 609.5 s measured on 18 December 2026)."""
    if factor is None:
        factor = DEFAULT_REALTIME_FACTOR[engine]
    ms = max(MIN_ESTIMATE_MS, int(len(text) * AUDIO_MS_PER_CHAR * factor))
    return ms + (COLD_LOAD_MS[engine] if cold else 0)


def audio_url(job_id: str) -> str:
    """Return the browser-reachable playback URL.

    Inside Docker `host.docker.internal:7712` resolves; from the learner's
    browser it does not — Chrome cannot look it up and the autoplay shim
    must rewrite it.  To avoid that rewrite and make the URL work in every
    context (browser, mobile, curl), default to `localhost:7712` and let an
    operator override via `VOICE_PUBLIC_BASE_URL` (e.g. a reverse-proxied
    HTTPS hostname).  Container-to-container traffic (LibreChat → voice)
    never uses this field — it goes through MCP SSE directly."""
    import os
    base = os.environ.get("VOICE_PUBLIC_BASE_URL", "http://localhost:7712").rstrip("/")
    return f"{base}/voice/play/{job_id}.wav"
