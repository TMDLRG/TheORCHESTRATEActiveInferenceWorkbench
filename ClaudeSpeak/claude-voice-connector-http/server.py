#!/usr/bin/env python3
"""
Thin HTTP wrapper around the Piper TTS engine shipped with
`claude-voice-connector-stdio`.  Exposes two endpoints:

    GET  /voices         -> JSON list of {short_name, name, gender, locale, description,
                            engine, realtime_factor, expected_realtime_factor, slow, ...}:
                            how fast each voice is here (null until measured; `slow` = it
                            cannot keep up with playback)
    POST /speak          -> audio/wav bytes

and the job API the Phoenix narrator uses for long texts, one segment per job:

    POST /voice/submit         -> {job_id, status, ...}
    GET  /voice/status/{id}    -> {status: queued | synthesizing | done | error | stopped}
    GET  /voice/play/{id}.wav  -> audio/wav once done
    POST /voice/stop/{id}      -> stop a job nobody will play any more

The companion STDIO MCP server plays audio through the host sounddevice;
that is the right path for LibreChat, Claude Code, and Qwen-as-agent.  For
a browser narrator we need raw audio bytes, which this server provides.

Usage:
    cd ClaudeSpeak/claude-voice-connector-http
    python server.py                  # binds 127.0.0.1:7712 by default
    PORT=7712 python server.py

Or via uvicorn if preferred:
    uvicorn server:app --host 127.0.0.1 --port 7712

Dependencies: fastapi, uvicorn, plus whatever the STDIO connector already
requires (piper-tts, onnxruntime, pyyaml, …).  The sibling venv at
`ClaudeSpeak/claude-voice-connector-stdio/.venv` is expected to contain
them; this script imports from the STDIO source tree directly.
"""
from __future__ import annotations

import asyncio
import io
import os
import sys
import struct
import wave
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Optional

HERE = Path(__file__).resolve().parent
STDIO_SRC = HERE.parent / "claude-voice-connector-stdio" / "src"
if str(STDIO_SRC) not in sys.path:
    sys.path.insert(0, str(STDIO_SRC))

from fastapi import Depends, FastAPI, HTTPException, Request  # noqa: E402
from fastapi.middleware.cors import CORSMiddleware  # noqa: E402
from fastapi.responses import Response, JSONResponse  # noqa: E402
from pydantic import BaseModel, Field  # noqa: E402

from claude_voice_connector.config import ConnectorConfig  # noqa: E402
from claude_voice_connector.piper_tts import PiperTTS  # noqa: E402
from claude_voice_connector.piper_tts import VOICE_CATALOG as PIPER_CATALOG  # noqa: E402
from jobs import (  # noqa: E402
    JOBS,
    SPEAK_TIMEOUT_MAX_ENV,
    audio_url,
    speak_timeout_bounds,
    speak_timeout_s,
)
import security  # noqa: E402
from voice_catalog import VOICE_CATALOG, available_catalog, canonicalize  # noqa: E402


def warmup_enabled() -> bool:
    """Warm the default voice at start unless ``VOICE_WARMUP=0`` (tests turn it off)."""
    return os.environ.get("VOICE_WARMUP", "1").strip().lower() not in ("0", "false", "no")


@asynccontextmanager
async def lifespan(app_: FastAPI):
    """Start loading the default voice as soon as the service starts (on a worker
    thread; ``/healthz`` reports ``warmup``: warming, then warm).

    A cold start made the first sentence take 5-7 s instead of 0.3 s.  Loading the
    ONNX model also holds Python's GIL for about 4 s, during which the whole service
    (``/healthz`` included) does not answer: better once at start than in the middle
    of a learner's first narration.  A request that arrives during the warm-up waits
    for the same model load instead of starting a second one."""
    app_.state.warmup_task = None
    if warmup_enabled():
        app_.state.warmup_task = asyncio.create_task(asyncio.to_thread(JOBS.warm_up))
    yield


app = FastAPI(title="ClaudeSpeak HTTP", version="0.1.0", lifespan=lifespan)

# CORS is an allow-list (VOICE_ALLOWED_ORIGINS), never "*": the Phoenix reverse
# proxy at /speech/* makes the Narrator request same-origin, so only LibreChat
# (and an explicitly configured origin) needs cross-origin access (#46).
app.add_middleware(
    CORSMiddleware,
    allow_origins=security.allowed_origins(),
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-Voice-Token"],
    expose_headers=[
        "X-Duration-Ms",
        "X-Voice",
        "X-Engine",
        "X-Sample-Rate",
    ],
)

_tts: Optional[PiperTTS] = None


def require_token(request: Request) -> None:
    """FastAPI dependency: enforce ``VOICE_API_TOKEN`` when one is configured."""
    failure = security.auth_failure(security.extract_token(request.headers))
    if failure is not None:
        status, message = failure
        raise HTTPException(status_code=status, detail=message, headers={"WWW-Authenticate": "Bearer"})


def tts() -> PiperTTS:
    global _tts
    if _tts is None:
        cfg = ConnectorConfig()
        _tts = PiperTTS(cfg)
    return _tts


class SpeakRequest(BaseModel):
    text: str = Field(..., min_length=1, max_length=security.MAX_TEXT_CHARS)
    voice: Optional[str] = Field(None, description="Voice short_name (e.g. en_GB-jenny_dioco-medium)")
    rate: Optional[str] = Field(None, description="Rate like '+10%' / '-5%'")


def pcm16_to_wav_bytes(pcm: bytes, sample_rate: int) -> bytes:
    """Wrap raw int16 mono PCM in a minimal WAV container."""
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)  # int16
        w.setframerate(sample_rate)
        w.writeframes(pcm)
    return buf.getvalue()


@app.get("/assets/voice-autoplay.js")
async def autoplay_shim():
    """Serve the browser-side autoplay shim.

    Mounted into LibreChat via the mounted index.html override — every page
    load injects a `<script src="http://<host>:7712/assets/voice-autoplay.js">`
    so `speak~voice` tool calls auto-play without the learner having to
    install a bookmarklet or userscript."""
    import pathlib
    candidates = [
        pathlib.Path("/app/claude-voice-connector-http/voice-autoplay.js"),
        pathlib.Path(__file__).resolve().parent / "voice-autoplay.js",
    ]
    for p in candidates:
        if p.exists():
            return Response(
                content=p.read_bytes(),
                media_type="application/javascript; charset=utf-8",
                headers={"Cache-Control": "no-store"},
            )
    raise HTTPException(status_code=404, detail="voice-autoplay.js not in image")


@app.get("/voices")
async def list_voices():
    """The installed voices, each with how fast it is on this machine: ``realtime_factor``
    (synthesis time / audio duration, the median of its last jobs; null until it has
    been measured), ``expected_realtime_factor`` (that, or the measured default of its
    engine) and ``slow`` (the expected factor is above 0.8: it cannot keep up with
    playback, so a chapter read with it has pauses)."""
    return JSONResponse(JOBS.voice_listing())


@app.get("/healthz")
async def healthz():
    # warmup: cold | warming | warm | failed | skipped (VOICE_WARMUP=0 leaves it cold).
    return {"ok": True, "voices": list(available_catalog().keys()), "warmup": JOBS.warm_state}


@app.get("/voice/play/{job_id}.wav")
async def voice_play(job_id: str):
    """Stream a completed job's rendered WAV back to the caller.

    The MCP `speak` tool returns an `audio_url` pointing here; the learner's
    browser (Phoenix Narrator or a LibreChat client-side autoplay shim) fetches
    the bytes from this endpoint and plays them.  Returns 404 if the job isn't
    known, 425 (Too Early) if it's still queued/synthesizing."""
    job = JOBS.status(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="unknown job_id")
    if job.status == "error":
        raise HTTPException(status_code=500, detail="synthesis failed")
    if job.status == "stopped":
        raise HTTPException(status_code=410, detail="job was stopped")
    if job.status != "done" or not job.wav:
        raise HTTPException(status_code=425, detail=f"job not done: {job.status}")
    return Response(
        content=job.wav,
        media_type="audio/wav",
        headers={
            "Cache-Control": "no-store",
            "X-Duration-Ms": str(job.duration_ms),
            "X-Voice": job.voice,
            "X-Sample-Rate": str(job.sample_rate),
        },
    )


@app.get("/voice/status/{job_id}")
async def voice_status(job_id: str):
    job = JOBS.status(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="unknown job_id")
    return JSONResponse(
        {
            "job_id": job.id,
            "status": job.status,
            "duration_ms": job.duration_ms,
            "voice": job.voice,
            "audio_url": audio_url(job.id) if job.status == "done" else None,
            "error": job.error,
            # The service's own estimate: the whole job, and what is left of it (the
            # jobs of the same engine ahead of it included while it is queued).
            "estimated_ms": job.estimated_ms,
            "remaining_ms": JOBS.eta_ms(job),
        }
    )


@app.get("/voice/queue")
async def voice_queue(request: Request):
    # Job ids and narration text are only disclosed to an authenticated caller.
    private = security.is_authenticated(request.headers)
    return JSONResponse({"jobs": JOBS.list_queue(include_private=private)})


@app.post("/voice/submit", dependencies=[Depends(require_token)])
async def voice_submit(req: SpeakRequest):
    """Enqueue a job via HTTP (parity with the MCP `speak` tool).

    Phoenix + the client-side audio autoplay shim can POST here directly
    when they don't want to drive MCP.  Returns the same payload shape the
    MCP tool returns, including the host-reachable `audio_url`."""
    voice = canonicalize(req.voice or "piper_jenny")
    try:
        submission = JOBS.submit(req.text, voice, req.rate)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e)) from e
    if submission is None:
        raise HTTPException(status_code=429, detail="queue_full")
    job, queued_behind = submission
    return JSONResponse(
        {
            "job_id": job.id,
            "status": "queued" if queued_behind > 0 else "synthesizing",
            "queued_behind": queued_behind,
            "estimated_ms": job.estimated_ms,
            # URL is valid even before synthesis completes — the playback
            # endpoint returns HTTP 425 until `done`, which the shim
            # interprets as "retry".
            "audio_url": audio_url(job.id),
            "voice": voice,
        }
    )


@app.post("/voice/stop/{job_id}", dependencies=[Depends(require_token)])
async def voice_stop(job_id: str):
    """Stop one queued or synthesizing job: the narrator calls this for the segment it
    had asked for ahead when the learner presses Stop.  Only ``job_id`` is touched;
    stopping every job stays with the MCP ``stop_speaking`` tool."""
    if JOBS.status(job_id) is None:
        raise HTTPException(status_code=404, detail="unknown job_id")
    return JSONResponse({"stopped": JOBS.stop(job_id)})


@app.post("/speak", dependencies=[Depends(require_token)])
async def speak(req: SpeakRequest):
    """Synchronous `speak` for one short text (Phoenix `/speech/speak`).  Long texts
    (the Narrator's chapters and sessions) use the job API, one segment per job.

    Every engine goes through the shared job queue, so the global
    MAX_INFLIGHT + MAX_QUEUED limit applies and synthesis runs on a worker
    thread instead of the HTTP event loop (#22).  The handler polls until the
    job is done and streams the WAV back."""
    requested = req.voice or "piper_jenny"
    voice = canonicalize(requested)
    if voice not in VOICE_CATALOG:
        raise HTTPException(status_code=400, detail="unknown voice")
    try:
        submission = JOBS.submit(req.text, voice, req.rate)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e)) from e
    if submission is None:
        raise HTTPException(status_code=429, detail="queue_full")
    job, _ = submission
    # The wait follows the job's own estimate (queue included): a flat 300 s for XTTS
    # was a third of what a long text needed and nearly all a cold start used (263 s).
    eta_ms = JOBS.eta_ms(job)
    limit_s = speak_timeout_s(eta_ms)
    try:
        await asyncio.wait_for(job.done_event.wait(), timeout=limit_s)
    except asyncio.TimeoutError:
        JOBS.stop(job.id)
        return _speak_timed_out(job, eta_ms, limit_s)
    s = JOBS.status(job.id)
    if s is None:
        raise HTTPException(status_code=500, detail="job vanished")
    if s.status == "error":
        raise HTTPException(status_code=500, detail="synthesis failed")
    if s.status == "stopped":
        raise HTTPException(status_code=410, detail="job was stopped")
    return Response(
        content=s.wav,
        media_type="audio/wav",
        headers={
            "Cache-Control": "no-store",
            "X-Duration-Ms": str(s.duration_ms),
            "X-Voice": voice,
            "X-Engine": s.engine,
            "X-Sample-Rate": str(s.sample_rate),
        },
    )


def _seconds(x: float) -> str:
    return f"{x:.0f}" if x >= 10 else f"{x:g}"


def _speak_timed_out(job, eta_ms: int, limit_s: float) -> JSONResponse:
    """The 504 for a /speak request that ran out of time: which voice, what limit, how
    long the service expected, and what to do about it."""
    factor = JOBS.speeds.expected(job.voice, job.engine)
    faster = JOBS.fastest_voice()
    faster_ok = faster is not None and faster != job.voice and (
        JOBS.speeds.expected(faster, VOICE_CATALOG[faster]["engine"]) < factor
    )
    _floor, ceiling = speak_timeout_bounds()
    advice = (f"use a faster voice ({faster}), " if faster_ok else "") + (
        f"send a shorter text, or raise {SPEAK_TIMEOUT_MAX_ENV} "
        f"(now {_seconds(ceiling)} s, the most /speak ever waits)"
    )
    message = (
        f"The voice {job.voice} did not finish within {_seconds(limit_s)} s, so /speak stopped it. "
        f"On this machine that voice takes about {factor:g}x as long as the speech it makes "
        f"(estimate for this text: {_seconds(eta_ms / 1000)} s). To have this read: {advice}."
    )
    return JSONResponse(
        status_code=504,
        content={
            "detail": message,
            "error": "synthesis_timed_out",
            "voice": job.voice,
            "engine": job.engine,
            "limit_s": round(limit_s, 2),
            "estimated_s": round(eta_ms / 1000, 2),
            "expected_realtime_factor": round(factor, 3),
            "faster_voice": faster if faster_ok else None,
        },
    )


def main():
    import uvicorn

    port = int(os.environ.get("CLAUDE_SPEAK_PORT", "7712"))
    host = security.bind_host("CLAUDE_SPEAK_HOST")
    uvicorn.run(app, host=host, port=port, log_level="info")


if __name__ == "__main__":
    main()
