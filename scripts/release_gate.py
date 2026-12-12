#!/usr/bin/env python3
"""Copyright release gate (BOOK_SOURCES.md, BRANDING.md section 9, #118).

Fails (exit 1) when a release candidate would ship material it must not:

1. a gitignored book source file is tracked in git;
2. a tracked text file contains a verbatim run of >= SHINGLE words that also
   appears in a protected (commercial) Polzin book. Matching is done against
   salted-free SHA-1 *fingerprints* stored in ``scripts/release_gate_fingerprints.txt``
   -- hashes of 12-word windows, never the prose itself, so the list is itself
   copyright-safe. Active Inference (CC BY-NC-ND) extracts under ``priv/book``
   are licensed and exempt, but must carry a NOTICE.md;
3. attribution is missing: ``NOTICE`` at the root and ``NOTICE.md`` beside the
   committed extracts, and the Dockerfile must copy LICENSE + NOTICE.

Usage:
    python scripts/release_gate.py                     # run the gate
    python scripts/release_gate.py --build-fingerprints FILE [FILE...]
        # regenerate the fingerprint list from local copies of the protected books
"""
from __future__ import annotations

import argparse
import hashlib
import re
import subprocess
import sys
from pathlib import Path

SHINGLE = 12
SAMPLE_MOD = 4  # keep windows whose hash % 4 == 0 (deterministic winnowing-lite)
REPO = Path(__file__).resolve().parents[1]
FINGERPRINTS = REPO / "scripts" / "release_gate_fingerprints.txt"

FORBIDDEN_TRACKED = [
    "THE ORCHESTRATE METHOD.txt",
    "LEVEL_UP_KDP_Interior.pdf",
    "book_9780262369978.pdf",
    "book_9780262369978 (1).txt",
    "book_9780262369978.txt",
]
TEXT_EXT = {".md", ".txt", ".ex", ".exs", ".heex", ".eex", ".json", ".yml", ".yaml", ".py", ".html", ".js", ".mjs", ".sh", ".ps1", ".toml"}
# Licensed (CC BY-NC-ND) material and the gate's own data are exempt from the scan.
EXEMPT_PREFIXES = (
    "active_inference/apps/workbench_web/priv/book/",
    "active_inference/apps/workbench_web/priv/static/book/",
    "scripts/release_gate_fingerprints.txt",
    "jido/",
    "knowledgebase/jido/",
)

_WORD = re.compile(r"[a-z0-9']+")


def _words(text: str) -> list[str]:
    return _WORD.findall(text.lower())


def _digest(words: list[str]) -> int:
    return int.from_bytes(hashlib.sha1(" ".join(words).encode()).digest()[:4], "big")


def fingerprints_of(text: str) -> set[str]:
    ws = _words(text)
    out = set()
    for i in range(0, max(len(ws) - SHINGLE + 1, 0)):
        h = _digest(ws[i : i + SHINGLE])
        if h % SAMPLE_MOD == 0:
            out.add(f"{h:08x}")
    return out


def load_fingerprints(path: Path = FINGERPRINTS) -> set[str]:
    if not path.exists():
        return set()
    return {l.strip() for l in path.read_text().splitlines() if l.strip() and not l.startswith("#")}


def tracked_files(root: Path) -> list[str]:
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    return [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]


def check(root: Path = REPO, fingerprints: set[str] | None = None) -> list[str]:
    """Return a list of human-readable problems (empty list = pass)."""
    problems: list[str] = []
    fps = load_fingerprints(root / "scripts" / "release_gate_fingerprints.txt") if fingerprints is None else fingerprints
    files = tracked_files(root)

    for bad in FORBIDDEN_TRACKED:
        if bad in files:
            problems.append(f"protected book source is tracked in git: {bad}")

    if fps:
        for rel in files:
            p = Path(rel)
            if p.suffix.lower() not in TEXT_EXT or rel.startswith(EXEMPT_PREFIXES):
                continue
            try:
                text = (root / rel).read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            hits = fingerprints_of(text) & fps
            if hits:
                problems.append(f"{rel}: {len(hits)} verbatim 12-word window(s) match a protected book")

    notice = root / "NOTICE"
    if not notice.exists():
        problems.append("NOTICE is missing at the repository root")
    elif "CC BY-NC-ND" not in notice.read_text(encoding="utf-8", errors="ignore"):
        problems.append("NOTICE does not carry the CC BY-NC-ND attribution")
    book_dirs = [d for d in ("priv/book", "priv/static/book") if any(f.startswith(f"active_inference/apps/workbench_web/{d}/") for f in files)]
    for d in book_dirs:
        if f"active_inference/apps/workbench_web/{d}/NOTICE.md" not in files:
            problems.append(f"{d} ships book material without a NOTICE.md beside it")
    dockerfile = root / "Dockerfile"
    if dockerfile.exists():
        df = dockerfile.read_text(encoding="utf-8", errors="ignore")
        if "NOTICE" not in df or "LICENSE" not in df:
            problems.append("Dockerfile does not copy LICENSE and NOTICE into the image")
    return problems


def build_fingerprints(sources: list[Path], out: Path = FINGERPRINTS) -> int:
    fps: set[str] = set()
    for src in sources:
        fps |= fingerprints_of(src.read_text(encoding="utf-8", errors="ignore"))
    header = (
        "# Release-gate fingerprints: 32-bit hashes of 12-word windows from the\n"
        "# protected Polzin books (sampled 1/4). Hashes only, no prose.\n"
        "# Regenerate: python scripts/release_gate.py --build-fingerprints <book.txt>...\n"
    )
    out.write_text(header + "\n".join(sorted(fps)) + "\n", encoding="utf-8", newline="\n")
    return len(fps)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--build-fingerprints", nargs="+", metavar="FILE")
    args = ap.parse_args(argv)
    if args.build_fingerprints:
        n = build_fingerprints([Path(f) for f in args.build_fingerprints])
        print(f"wrote {n} fingerprints to {FINGERPRINTS}")
        return 0
    problems = check()
    if not load_fingerprints():
        problems.append("fingerprint list is empty/missing: copy-protection scan did not run")
    for p in problems:
        print(f"RELEASE GATE FAIL: {p}")
    if not problems:
        print("release gate: OK")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
