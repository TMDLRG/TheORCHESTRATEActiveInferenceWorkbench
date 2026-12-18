"""The image's XTTS-v2 preload must land where the service looks for it at run time.

The Dockerfile downloads XTTS-v2 (1.8 GB) while building, as root, and runs the service
as `voicesvc`. It set COQUI_TTS_HOME, which nothing reads: coqui-tts takes its model
folder from TTS_HOME (`trainer.io.get_user_data_dir`) and downloads XTTS-v2 with
huggingface_hub, whose cache follows HF_HOME. So the preload went to
/root/.cache/huggingface, which `voicesvc` can neither read nor finds (it looks in
/home/voicesvc/.cache/huggingface), and the first XTTS request downloaded the model again.
Observed in the built image on 18 December 2026.
"""
from __future__ import annotations

import re
import shlex
from pathlib import Path

DOCKERFILE = Path(__file__).resolve().parents[1] / "Dockerfile"
PRELOAD = "xtts_v2"
# The variables the libraries read for their model caches.
CACHE_VARS = ("HF_HOME", "TTS_HOME")


def instructions(text: str) -> list[tuple[str, str]]:
    """(INSTRUCTION, arguments) pairs, continuation lines joined, comment lines dropped."""
    out: list[tuple[str, str]] = []
    current = ""
    for line in text.splitlines():
        if line.strip().startswith("#"):
            continue
        if line.rstrip().endswith("\\"):
            current += line.rstrip()[:-1] + " "
            continue
        current += line
        if current.strip():
            word, _, rest = current.strip().partition(" ")
            out.append((word.upper(), rest.strip()))
        current = ""
    return out


def env_assignments(args: str) -> dict[str, str]:
    return dict(part.split("=", 1) for part in shlex.split(args) if "=" in part)


def test_model_caches_are_set_before_the_preload_and_owned_by_the_runtime_user():
    steps = instructions(DOCKERFILE.read_text(encoding="utf-8"))
    env: dict[str, str] = {}
    preload_env = None
    owned: list[str] = []
    user = last_user = None
    for word, args in steps:
        if word == "ENV":
            env.update(env_assignments(args))
        elif word == "RUN" and PRELOAD in args and preload_env is None:
            preload_env = dict(env)
        elif word == "RUN" and "chown" in args:
            m = re.search(r"chown -R (\S+):\S+ ([^&;]+)", args)
            if m:
                owned += m.group(2).split()
                user = m.group(1)
        elif word == "USER":
            last_user = args
    assert preload_env is not None, "no XTTS preload step found"
    assert user and last_user == user, "the service does not run as the user who owns the caches"
    for var in CACHE_VARS:
        assert var in preload_env, (
            f"{var} is not set before the XTTS preload: the model goes under /root and the "
            f"runtime user downloads it again"
        )
        path = preload_env[var].replace("${", "$").strip('"')
        assert any(path == d or path.startswith(d.rstrip("/") + "/") for d in owned), (
            f"{var}={path} is not chowned to {user}"
        )
