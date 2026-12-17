"""Run every seeder in order: files -> agents -> export.

``suite_content.json`` (the generators' input) is gitignored and has no
exporter in this repo, so on a fresh clone the generators are skipped and the
*committed* ``agents.generated.yaml`` / ``prompts.generated.yaml`` are used.
The tutors do not need ``files.py`` (chapter search): when it fails, the other
steps still run, the last lines say what is missing, and the exit code is that of
``files.py``. Any other failing step aborts with that step's exit code (#82)."""
from __future__ import annotations

import runpy
import sys
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from common import SUMMARY  # noqa: E402

CONTENT = "scripts/.suite/state/suite_content.json"

#: generator script -> (input it needs, committed output it refreshes)
GENERATORS = {
    "agents_from_content.py": (CONTENT, "agents.generated.yaml"),
    "prompts_from_content.py": (CONTENT, "prompts.generated.yaml"),
}

STEPS = (
    "files.py",
    "agents_from_content.py",
    "agents.py",
    "prompts_from_content.py",
    "purge_old_prompts.py",
    "prompts.py",
    "memories.py",
    "export_agent_ids.py",
    "globalize.py",
)

#: Steps that the following ones can do without -> what to say when one fails without a word.
OPTIONAL = {"files.py": "CHAPTER SEARCH IS MISSING or incomplete: files.py broke off, see the lines before."}


def should_skip(name: str, here: Path = HERE) -> str | None:
    """Reason to skip generator ``name`` (input absent, output committed), else None."""
    if name not in GENERATORS:
        return None
    needs, output = GENERATORS[name]
    # The same path the generators read (<repo>/scripts/.suite/state/).
    if not (here.parent.parent / needs).exists() and (here / output).exists():
        return f"{needs} absent; using committed {output}"
    return None


def _run(name: str) -> int:
    reason = should_skip(name)
    if reason:
        print(f"\n=== skipping {name} ({reason}) ===", flush=True)
        return 0
    print(f"\n=== running {name} ===", flush=True)
    try:
        runpy.run_path(str(HERE / name), run_name="__main__")
    except SystemExit as e:
        if e.code not in (0, None):
            return e.code if isinstance(e.code, int) else 1
    except Exception:
        traceback.print_exc()
        return 1
    return 0


def main() -> int:
    # Order matters: generators before seeders; purge after generators but
    # before prompts.py so stale groups go first; globalize.py last so it
    # finds every seeded agent + prompt group.
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)  # in a log, keep the order of print and stderr
    SUMMARY.clear()
    result = 0
    for mod in STEPS:
        rc = _run(mod)
        if rc and mod in OPTIONAL:
            result = rc
            SUMMARY[:] = SUMMARY or [OPTIONAL[mod]]
            print(f"[seed] {mod} failed (exit {rc}); going on with the other steps", file=sys.stderr)
        elif rc:
            print(f"[seed] {mod} failed (exit {rc}); aborting", file=sys.stderr)
            return rc
    if result:
        print("[seed] INCOMPLETE: agents, prompts and access for learners are set up.", file=sys.stderr)
        for line in SUMMARY:
            print(f"[seed] {line}", file=sys.stderr)
    return result


if __name__ == "__main__":
    sys.exit(main())
