#!/usr/bin/env python3
"""Copyright release gate (BOOK_SOURCES.md, BRANDING.md section 9, #118).

Fails (exit 1) when a release candidate would ship material it must not:

1. a gitignored book source file is tracked in git;
2. a tracked file, whatever its extension, contains a verbatim run of >= SHINGLE
   words that also appears in a protected (commercial) Polzin book. Matching is
   done against salted-free SHA-1 *fingerprints* stored in
   ``scripts/release_gate_fingerprints.txt`` -- 64-bit hashes of EVERY 12-word
   window of the books (#118: keeping one window in four caught a copied 12-word
   run only a quarter of the time), never the prose itself, so the list is itself
   copyright-safe. PDF, e-book, office
   and archive files cannot be read this way, so tracking one is a failure
   unless it is listed in ALLOWED_DOCUMENTS. The licensed Active Inference
   extracts under ``priv/book`` must carry a NOTICE.md;
3. attribution is missing: ``NOTICE`` at the root and ``NOTICE.md`` beside the
   committed extracts, and the Dockerfile must copy LICENSE + NOTICE;
4. the licence wording is inconsistent (#118, #319): NOTICE says the excerpts are
   MODIFIED from the publisher's layout, so no tracked document or app page may
   call them "verbatim excerpts", "derivative extracts" or "compliant
   derivatives", and the licence notes may not call them "unmodified".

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
# Every window is kept. 64-bit hashes keep chance matches away: about 1e6 windows in
# the repository against about 1e5 fingerprints is ~1e-8 expected false matches.
DIGEST_BYTES = 8
REPO = Path(__file__).resolve().parents[1]
FINGERPRINTS = REPO / "scripts" / "release_gate_fingerprints.txt"

FORBIDDEN_TRACKED = [
    "THE ORCHESTRATE METHOD.txt",
    "LEVEL_UP_KDP_Interior.pdf",
    "book_9780262369978.pdf",
    "book_9780262369978 (1).txt",
    "book_9780262369978.txt",
]
# Containers the text scan cannot see into (compressed or encoded content).
DOCUMENT_EXT = {".pdf", ".epub", ".mobi", ".azw", ".azw3", ".kfx", ".fb2", ".djvu", ".doc", ".docx", ".odt",
                ".pages", ".zip", ".7z", ".rar", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".zst"}
# The same, recognised by content, so renaming the file does not get it through.
DOCUMENT_MAGIC = (b"%PDF", b"PK\x03\x04", b"\x1f\x8b", b"BZh9", b"\xfd7zXZ\x00", b"7z\xbc\xaf\x27\x1c",
                  b"Rar!", b"\xd0\xcf\x11\xe0", b"\x28\xb5\x2f\xfd", b"AT&TFORM")
# Pictures and sound: no prose to scan.
MEDIA_MAGIC = (b"\x89PNG", b"\xff\xd8\xff", b"GIF8", b"ID3", b"\xff\xfb", b"\xff\xf3", b"RIFF", b"OggS", b"wOF")
# Tracked documents that a person has checked and that may ship (none today).
ALLOWED_DOCUMENTS: frozenset[str] = frozenset()
# The licensed (CC BY-NC-ND) Active Inference excerpts. They share a stock phrase
# or two with the protected books, so the word-window match skips exactly these
# names; anything else placed beside them is scanned.
LICENSED_EXCERPT = re.compile(
    r"active_inference/apps/workbench_web/priv/(static/)?book/"
    r"(chapters/(preface|ch\d\d)|sessions/[a-z-]+__s\d+_[a-z0-9_]+)\.txt"
)
# Upstream Jido and the gate's own data.
EXEMPT_PREFIXES = (
    "scripts/release_gate_fingerprints.txt",
    "jido/",
    "knowledgebase/jido/",
)

_WORD = re.compile(r"[a-z0-9']+")

# Licence wording (#118, #319). The book excerpts are modified (layout), so these
# descriptions contradict NOTICE wherever they appear in docs or app pages.
WORDING_EXT = {".md", ".ex", ".exs", ".heex", ".eex", ".html", ".txt", ".yaml", ".yml"}
WORDING_FORBIDDEN = re.compile(r"verbatim (derivative )?excerpts?|derivative extracts?|compliant derivatives?", re.I)
# Files that state what the book material is; "unmodified" may not describe it there.
LICENCE_NOTES = ("NOTICE", "BOOK_SOURCES.md", "BRANDING.md", "README.md", "docs/BOOK_AUDIO_PROVENANCE.md",
                 "active_inference/apps/workbench_web/priv/book/NOTICE.md",
                 "active_inference/apps/workbench_web/priv/static/book/NOTICE.md")
# Text that quotes the forbidden words on purpose: this gate and the tests of it.
WORDING_EXEMPT = ("scripts/release_gate.py", "scripts/tests/", "docs/workbench_inventory/")


def _words(text: str) -> list[str]:
    return _WORD.findall(text.lower())


def _digest(words: list[str]) -> str:
    return hashlib.sha1(" ".join(words).encode()).digest()[:DIGEST_BYTES].hex()


def fingerprints_of(text: str) -> set[str]:
    ws = _words(text)
    return {_digest(ws[i : i + SHINGLE]) for i in range(0, max(len(ws) - SHINGLE + 1, 0))}


def wording_problems(rel: str, text: str) -> list[str]:
    """Licence-wording faults in one tracked file (empty list = fine)."""
    if rel.startswith(WORDING_EXEMPT) or "/test/" in rel or LICENSED_EXCERPT.fullmatch(rel):
        return []
    name = Path(rel).name
    if Path(rel).suffix.lower() not in WORDING_EXT and name not in ("NOTICE", ".gitignore"):
        return []
    problems = []
    for n, line in enumerate(text.splitlines(), 1):
        m = WORDING_FORBIDDEN.search(line)
        if m:
            problems.append(f"{rel}:{n}: calls the book material \"{m.group(0)}\"; NOTICE says the excerpts are modified")
        if rel in LICENCE_NOTES and re.search(r"\bunmodified\b", line, re.I):
            problems.append(f"{rel}:{n}: calls the book material \"unmodified\"; NOTICE says the excerpts are modified")
    return problems


def load_fingerprints(path: Path = FINGERPRINTS) -> set[str]:
    if not path.exists():
        return set()
    return {l.strip() for l in path.read_text().splitlines() if l.strip() and not l.startswith("#")}


def tracked_files(root: Path) -> list[str]:
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    return [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]


def readable_text(rel: str, data: bytes) -> str | None:
    """The words to scan in ``data``, or ``None`` for pictures, sound and models."""
    if data.startswith(MEDIA_MAGIC) or (rel.lower().endswith(".onnx") and b"\0" in data):
        return None
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        return data.decode("utf-16", errors="ignore")
    # Dropping NULs also reads UTF-16 without a byte-order mark.
    return data.replace(b"\0", b"").decode("utf-8", errors="ignore")


def check(root: Path = REPO, fingerprints: set[str] | None = None) -> list[str]:
    """Return a list of human-readable problems (empty list = pass)."""
    problems: list[str] = []
    fps = load_fingerprints(root / "scripts" / "release_gate_fingerprints.txt") if fingerprints is None else fingerprints
    files = tracked_files(root)

    for bad in FORBIDDEN_TRACKED:
        if bad in files:
            problems.append(f"protected book source is tracked in git: {bad}")

    for rel in files:
        if rel.startswith(EXEMPT_PREFIXES):
            continue
        try:
            data = (root / rel).read_bytes()
        except OSError:
            continue  # deleted in the worktree, or a submodule
        if Path(rel).suffix.lower() in DOCUMENT_EXT or data.startswith(DOCUMENT_MAGIC):
            if rel not in ALLOWED_DOCUMENTS:
                problems.append(f"{rel}: document or archive that cannot be checked for book text")
            continue
        text = readable_text(rel, data)
        problems.extend(wording_problems(rel, text or ""))
        if not fps or LICENSED_EXCERPT.fullmatch(rel):
            continue
        hits = fingerprints_of(text) & fps if text else set()
        if hits:
            problems.append(f"{rel}: {len(hits)} verbatim 12-word window(s) match a protected book")

    notice = root / "NOTICE"
    if not notice.exists():
        problems.append("NOTICE is missing at the repository root")
    elif "CC BY-NC-ND" not in notice.read_text(encoding="utf-8", errors="ignore"):
        problems.append("NOTICE does not carry the CC BY-NC-ND attribution")
    elif book_material(files) and "MODIFIED" not in notice.read_text(encoding="utf-8", errors="ignore"):
        problems.append("NOTICE does not say that the book excerpts are MODIFIED from the publisher's layout")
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


def book_material(files: list[str]) -> bool:
    return any(LICENSED_EXCERPT.fullmatch(f) for f in files)


def build_fingerprints(sources: list[Path], out: Path = FINGERPRINTS) -> int:
    fps: set[str] = set()
    for src in sources:
        fps |= fingerprints_of(src.read_text(encoding="utf-8", errors="ignore"))
    header = (
        "# Release-gate fingerprints: 64-bit hashes (first 8 bytes of SHA-1) of every\n"
        "# 12-word window of the protected Polzin books. Hashes only, no prose.\n"
        "# Regenerate: python scripts/release_gate.py --build-fingerprints <book.txt>...\n"
        "# (a PDF book: extract its text first, e.g. with PyMuPDF and with pdftotext, and pass both)\n"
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
