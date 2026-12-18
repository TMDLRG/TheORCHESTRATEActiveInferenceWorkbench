"""Voice catalog for the dual-engine voice service.

Lists every voice the LLM agent can pick, keyed by short_name.  Each entry
declares its engine (`piper` or `xtts`) + the engine-specific parameters.

Target per user addendum: both TTS (Piper) and XTTS engines supported, with
at least 5 total voices bundled and ready to use.
"""
from __future__ import annotations

import importlib.util
import os
from pathlib import Path
from typing import Literal, TypedDict


class VoiceEntry(TypedDict, total=False):
    engine: Literal["piper", "xtts"]
    name: str
    gender: str
    locale: str
    description: str
    # Piper-only
    piper_voice: str
    # XTTS-only
    xtts_speaker: str
    xtts_language: str


VOICE_CATALOG: dict[str, VoiceEntry] = {
    # --- Piper voices (CPU; about 20x faster than real time on 18 December 2026, see jobs.py) ---
    "piper_jenny": {
        "engine": "piper",
        "name": "Jenny (Piper)",
        "gender": "Female",
        "locale": "en-GB",
        "description": "British female, natural and warm (fast Piper TTS).",
        "piper_voice": "en_GB-jenny_dioco-medium",
    },
    "piper_amy": {
        "engine": "piper",
        "name": "Amy (Piper)",
        "gender": "Female",
        "locale": "en-US",
        "description": "American female, clear and professional (fast Piper TTS).",
        "piper_voice": "en_US-amy-medium",
    },
    "piper_alba": {
        "engine": "piper",
        "name": "Alba (Piper)",
        "gender": "Female",
        "locale": "en-GB",
        "description": "British female, gentle tone (fast Piper TTS).",
        "piper_voice": "en_GB-alba-medium",
    },
    "piper_ryan": {
        "engine": "piper",
        "name": "Ryan (Piper)",
        "gender": "Male",
        "locale": "en-US",
        "description": "American male, warm narration (fast Piper TTS).",
        "piper_voice": "en_US-ryan-high",
    },
    "piper_lessac": {
        "engine": "piper",
        "name": "Lessac (Piper)",
        "gender": "Female",
        "locale": "en-US",
        "description": "American female, bright and articulate (fast Piper TTS).",
        "piper_voice": "en_US-lessac-medium",
    },
    # --- XTTS-v2 voices (higher quality; on a CPU about 9x SLOWER than real time on 18 December
    # 2026, see jobs.py: for short phrases, not chapters) ---
    "xtts_female_warm": {
        "engine": "xtts",
        "name": "Claribel (XTTS)",
        "gender": "Female",
        "locale": "en-multi",
        "description": "High-quality multi-lingual XTTS voice — warm female.  Slower than real time on a CPU: for short phrases.",
        "xtts_speaker": "Claribel Dervla",
        "xtts_language": "en",
    },
    "xtts_male_calm": {
        "engine": "xtts",
        "name": "Damien (XTTS)",
        "gender": "Male",
        "locale": "en-multi",
        "description": "High-quality multi-lingual XTTS voice — calm male.  Slower than real time on a CPU: for short phrases.",
        "xtts_speaker": "Damien Black",
        "xtts_language": "en",
    },
}

# Backwards-compat: if an old voice short_name is passed (`en_GB-jenny_dioco-medium`),
# map to the new canonical id (`piper_jenny`) so existing bookmarks keep working.
LEGACY_ALIASES: dict[str, str] = {
    "en_GB-jenny_dioco-medium": "piper_jenny",
    "en_US-amy-medium": "piper_amy",
    "en_GB-alba-medium": "piper_alba",
}


def canonicalize(voice: str) -> str:
    """Map a caller-provided voice name to a canonical catalog key."""
    if voice in VOICE_CATALOG:
        return voice
    return LEGACY_ALIASES.get(voice, voice)


def models_dir() -> Path:
    """Where Piper ``.onnx`` models live (override with ``VOICE_MODELS_DIR``)."""
    env = os.environ.get("VOICE_MODELS_DIR")
    if env:
        return Path(env)
    return Path(__file__).resolve().parent.parent / "claude-voice-connector-stdio" / "models"


def is_available(key: str) -> bool:
    """True when ``key`` can actually be synthesized on this host (#81).

    Piper voices need their ``.onnx`` file on disk; XTTS voices need the
    optional ``TTS`` package.  The static catalog advertises more voices than
    a given install ships, so listings/validation use this instead."""
    entry = VOICE_CATALOG.get(canonicalize(key))
    if entry is None:
        return False
    if entry["engine"] == "piper":
        return (models_dir() / f"{entry['piper_voice']}.onnx").exists()
    return importlib.util.find_spec("TTS") is not None


def available_catalog() -> dict[str, VoiceEntry]:
    """The subset of :data:`VOICE_CATALOG` that is installed."""
    return {k: v for k, v in VOICE_CATALOG.items() if is_available(k)}
