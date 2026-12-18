"""The image's XTTS-v2 preload must land where the service looks for it at run time.

The Dockerfile downloads XTTS-v2 (1.8 GB) while building, as root, and runs the service
as `voicesvc`. It set COQUI_TTS_HOME, which nothing reads: coqui-tts takes its model
folder from TTS_HOME (`trainer.io.get_user_data_dir`) and downloads XTTS-v2 with
huggingface_hub, whose cache follows HF_HOME. So the preload went to
/root/.cache/huggingface, which `voicesvc` can neither read nor finds (it looks in
/home/voicesvc/.cache/huggingface), and the first XTTS request downloaded the model again.
Observed in the built image on 18 December 2026.

The caches must also be given to the runtime user in the preload's own layer: a chown in
a later layer stores the whole model in the image a second time (seen: +2.25 GB).
"""
from __future__ import annotations

import re
import shlex
from pathlib import Path

DOCKERFILE = Path(__file__).resolve().parents[1] / "Dockerfile"
PRELOAD = "xtts_v2"
# The variables the libraries read for their model caches.
CACHE_VARS = ("HF_HOME", "TTS_HOME")
CHOWN = re.compile(r"chown -R (\S+?):\S+ ([^&;|}]+)")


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


def expand(path: str, env: dict[str, str]) -> str:
    path = path.strip('"')
    return re.sub(r"\$\{?(\w+)\}?", lambda m: env.get(m.group(1), m.group(0)), path)


def under(path: str, dirs) -> bool:
    return any(path == d or path.startswith(d.rstrip("/") + "/") for d in dirs)


def parse():
    env: dict[str, str] = {}
    preload = None  # (env at the preload, {owner: [paths]} chowned in the preload's layer)
    later_chowns: list[str] = []
    runtime_user = runtime_uid = None
    for word, args in instructions(DOCKERFILE.read_text(encoding="utf-8")):
        if word == "ENV":
            env.update(env_assignments(args))
        elif word == "RUN":
            chowned = {}
            for owner, paths in CHOWN.findall(args):
                chowned.setdefault(owner, []).extend(expand(p, env) for p in shlex.split(paths))
            uid = re.search(r"useradd --uid (\d+)", args)
            if uid:
                runtime_uid = uid.group(1)
            if PRELOAD in args and preload is None:
                preload = (dict(env), chowned)
            elif preload is not None:
                later_chowns += [p for paths in chowned.values() for p in paths]
        elif word == "USER":
            runtime_user = args
    return preload, later_chowns, runtime_user, runtime_uid


def test_model_caches_are_set_before_the_preload_and_owned_by_the_runtime_user():
    preload, later_chowns, user, uid = parse()
    assert preload is not None, "no XTTS preload step found"
    env, chowned = preload
    owned = chowned.get(user, []) + chowned.get(uid, [])
    for var in CACHE_VARS:
        assert var in env, (
            f"{var} is not set before the XTTS preload: the model goes under /root and the "
            f"runtime user downloads it again"
        )
        assert under(env[var], owned), f"{var}={env[var]} is not given to {user} (uid {uid}) in the preload's layer"


def test_no_later_layer_copies_the_model_again():
    preload, later_chowns, _user, _uid = parse()
    env, _ = preload
    caches = [env[v] for v in CACHE_VARS if v in env]
    again = [p for p in later_chowns if under(p, caches) or any(under(c, [p]) for c in caches)]
    assert not again, f"a later chown copies the model caches into another layer: {again}"
