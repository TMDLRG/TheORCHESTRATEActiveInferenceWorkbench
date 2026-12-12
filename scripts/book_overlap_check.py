#!/usr/bin/env python3
"""Measure how much of derived text reuses a source book's own wording.

Used for the audio episodes under ``priv/static/book`` (docs/BOOK_AUDIO_PROVENANCE.md):
do their captions copy the book, or merely cover the same ideas?

    python scripts/book_overlap_check.py --book book.pdf --captions DIR [--top N]

``--book`` is a local copy (PDF needs ``pdftotext``; .txt works too). The book
is never read from, or written to, the repository. Output is numbers only unless
``--top N`` asks for the N most similar sentence pairs (do not paste those into
tracked files).

Two measures:
  * verbatim: share of the captions' 8-word and 5-word runs that also occur in
    the book (exact copying of wording);
  * sentence: for each caption sentence, word-level similarity (difflib ratio,
    1.0 = identical) to the closest book sentence, as a rough proxy for close
    paraphrase.
"""
from __future__ import annotations

import argparse
import collections
import difflib
import re
import subprocess
import sys
from pathlib import Path

STOP = set(
    "the a an of to in and or is are was were be been being that this these those it its as for "
    "on with by from at which who what when where how not but if then than so such can may will "
    "would could should have has had do does did also into onto about over under between within "
    "without more most less many much each other their there here we our us you your they them "
    "i he she his her".split()
)


def words(text: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", text.lower())


def content_words(text: str) -> list[str]:
    return [w for w in re.findall(r"[a-z]+", text.lower()) if w not in STOP and len(w) > 3]


def shingles(ws: list[str], n: int) -> set[tuple[str, ...]]:
    return {tuple(ws[i : i + n]) for i in range(len(ws) - n + 1)}


def clean_book(text: str) -> str:
    text = re.sub(r"Downloaded from http\S+ by guest on [^\n]*", "", text)
    text = re.sub(r"-\s*\n\s*", "", text)  # de-hyphenate line breaks
    return re.sub(r"\s+", " ", text)


def load_book(path: Path) -> str:
    if path.suffix.lower() == ".pdf":
        out = subprocess.run(["pdftotext", "-layout", str(path), "-"], capture_output=True)
        if out.returncode != 0:
            raise SystemExit("pdftotext failed; pass a .txt copy of the book instead")
        return clean_book(out.stdout.decode("utf-8", "replace"))
    return clean_book(path.read_text(encoding="utf-8", errors="replace"))


def vtt_text(path: Path) -> str:
    t = path.read_text(encoding="utf-8", errors="replace")
    t = re.sub(r"(?m)^(WEBVTT.*|\d+|[\d:.,]+\s*-->.*)$", "", t)
    return re.sub(r"\s+", " ", t)


def sentences(text: str, min_words: int = 8) -> list[str]:
    return [s.strip() for s in re.split(r"(?<=[.!?])\s+", text) if len(s.split()) >= min_words]


def measure(book_text: str, caption_texts: list[str], top: int = 0) -> dict:
    bw = words(book_text)
    b8, b5 = shingles(bw, 8), shingles(bw, 5)
    all_words: list[str] = []
    per_episode: list[float] = []
    for t in caption_texts:
        w = words(t)
        all_words += w
        s8 = shingles(w, 8)
        if s8:
            per_episode.append(sum(1 for x in s8 if x in b8) / len(s8))
    s8, s5 = shingles(all_words, 8), shingles(all_words, 5)

    bsents = sentences(book_text)
    index: dict[str, set[int]] = collections.defaultdict(set)
    for i, s in enumerate(bsents):
        for w in set(content_words(s)):
            index[w].add(i)
    best_rows: list[tuple[float, str, str]] = []
    for t in caption_texts:
        for s in sentences(t):
            counts: collections.Counter = collections.Counter()
            for w in set(content_words(s)):
                if len(index[w]) < 400:
                    for i in index[w]:
                        counts[i] += 1
            best, bi = 0.0, None
            for i, c in counts.most_common(6):
                if c < 3:
                    break
                r = difflib.SequenceMatcher(None, s.lower().split(), bsents[i].lower().split()).ratio()
                if r > best:
                    best, bi = r, i
            best_rows.append((best, s, bsents[bi] if bi is not None else ""))
    n = max(1, len(best_rows))
    ratios = sorted(r[0] for r in best_rows)
    result = {
        "caption_words": len(all_words),
        "verbatim_8word_pct": 100 * sum(1 for x in s8 if x in b8) / max(1, len(s8)),
        "verbatim_5word_pct": 100 * sum(1 for x in s5 if x in b5) / max(1, len(s5)),
        "episode_8word_max_pct": 100 * max(per_episode) if per_episode else 0.0,
        "sentences": len(best_rows),
        "sentence_ge_0_8_pct": 100 * sum(1 for r in ratios if r >= 0.8) / n,
        "sentence_ge_0_6_pct": 100 * sum(1 for r in ratios if r >= 0.6) / n,
        "sentence_median_similarity": ratios[len(ratios) // 2] if ratios else 0.0,
    }
    if top:
        result["top_pairs"] = sorted(best_rows, reverse=True)[:top]
    return result


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--book", required=True, type=Path)
    ap.add_argument("--captions", required=True, type=Path, help="directory of .vtt files")
    ap.add_argument("--top", type=int, default=0)
    args = ap.parse_args(argv)
    files = sorted(args.captions.glob("*.vtt"))
    if not files:
        raise SystemExit(f"no .vtt files in {args.captions}")
    res = measure(load_book(args.book), [vtt_text(f) for f in files], args.top)
    print(f"caption files: {len(files)}")
    for k, v in res.items():
        if k == "top_pairs":
            for r, a, b in v:
                print(f"  sim={r:.2f}\n    CAPTION: {a}\n    BOOK   : {b}")
        else:
            print(f"{k}: {v:.2f}" if isinstance(v, float) else f"{k}: {v}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
