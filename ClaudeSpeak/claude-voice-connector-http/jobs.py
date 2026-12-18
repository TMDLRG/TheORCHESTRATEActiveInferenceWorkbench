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
"""
from __future__ import annotations

import asyncio
import io
import logging
import re
import secrets
import threading
import time
import uuid
import wave
from dataclasses import dataclass, field
from typing import Literal, Optional

from voice_catalog import VOICE_CATALOG, canonicalize, is_available

log = logging.getLogger("voice.jobs")

JobStatus = Literal["queued", "synthesizing", "done", "error", "stopped"]

JOB_TTL_SECONDS = 300
MAX_INFLIGHT = 2  # one piper + one xtts can run concurrently
MAX_QUEUED = 8

# Warm-up: the voice loaded and the text synthesized once when the service starts.
WARMUP_VOICE = "piper_jenny"
WARMUP_TEXT = "Ready."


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
    # Set by stop(): synthesis threads poll it between sentences (#280).
    cancel: threading.Event = field(default_factory=threading.Event, repr=False)
    stop_event: Optional[asyncio.Event] = field(default=None, repr=False)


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


class JobStore:
    def __init__(self) -> None:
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
            job.status = "synthesizing"
            job.started_at = time.time()
            try:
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
                # stop_speaking may have run while the engine was busy: a
                # stopped job must stay stopped and must never gain audio (#46).
                if job.status == "synthesizing":
                    job.wav = wav
                    job.sample_rate = sr
                    job.duration_ms = dur_ms
                    job.status = "done"
            except Exception as exc:  # noqa: BLE001
                # Never surface raw exception text (absolute model paths, ...).
                log.warning("synthesis failed for job %s: %s", job.id, exc)
                if job.status == "synthesizing":
                    job.status = "error"
                    job.error = "synthesis failed"
            finally:
                job.finished_at = time.time()
                job.text = ""  # narration is not retained once the job is over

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
        job = Job(
            id=secrets.token_urlsafe(16),  # unguessable: the play URL is a capability
            text=text,
            voice=key,
            rate=rate,
            engine=engine,
            estimated_ms=estimate_ms(text, engine),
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
                    stopped.append(jid)
        return stopped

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


def estimate_ms(text: str, engine: str) -> int:
    """Rough synthesis-duration estimate for ``engine``.

    Piper is near real-time; XTTS on CPU is much slower.  ``engine`` has no
    default: a Piper default once reported XTTS jobs at a quarter of their time (#81)."""
    base_ms = max(500, len(text) * 50)
    return base_ms * 4 if engine == "xtts" else base_ms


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
