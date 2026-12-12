#!/usr/bin/env python3
"""
Generate WebVTT captions for the podcast MP3s (issue #144).

Captions are produced by speech-to-text from the audio itself, so they are
timed and nothing is invented. This needs the MP3s (committed under
priv/static/book/audio) and the optional dependency faster-whisper:

    pip install faster-whisper
    python apps/workbench_web/priv/book/make_captions.py            # all files
    python apps/workbench_web/priv/book/make_captions.py ch04_part02  # one file

Output: priv/static/book/captions/<name>.vtt. `WorkbenchWeb.Book.Captions`
adds a `<track>` to the players only for files that have a generated .vtt.
Review the output before committing (machine transcripts can mis-hear terms).
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent  # apps/workbench_web/priv
AUDIO = ROOT / "static" / "book" / "audio"
OUT = ROOT / "static" / "book" / "captions"


def vtt_time(seconds: float) -> str:
    ms = int(round(seconds * 1000))
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1000)
    return f"{h:02d}:{m:02d}:{s:02d}.{ms:03d}"


def to_vtt(segments) -> str:
    """segments: iterable of (start, end, text) -> WebVTT document."""
    lines = ["WEBVTT", ""]
    for start, end, text in segments:
        text = " ".join(text.split())
        if not text or end <= start:
            continue
        lines += [f"{vtt_time(start)} --> {vtt_time(end)}", text, ""]
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    try:
        from faster_whisper import WhisperModel
    except ImportError:
        print("faster-whisper is required: pip install faster-whisper", file=sys.stderr)
        return 2

    wanted = set(argv)
    files = sorted(AUDIO.rglob("*.mp3"))
    files = [f for f in files if not wanted or f.stem in wanted]
    if not files:
        print("no matching MP3s under", AUDIO, file=sys.stderr)
        return 1

    OUT.mkdir(parents=True, exist_ok=True)
    model = WhisperModel(os.environ.get("WHISPER_MODEL", "small"), device=os.environ.get("WHISPER_DEVICE", "cpu"), compute_type="int8")
    for f in files:
        segs, _info = model.transcribe(str(f), language="en", vad_filter=True)
        out = OUT / f"{f.stem}.vtt"
        with open(out, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(to_vtt((s.start, s.end, s.text) for s in segs))
        print("wrote", out.relative_to(ROOT))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
