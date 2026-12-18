#!/usr/bin/env python3
"""
Extract figure images from the Parr/Pezzulo/Friston 2022 PDF into
`priv/static/book/figures/fig_<N>_<M>.png` plus a `manifest.json` describing
what was cut (page, clip box, caption).

Fixes for issue #76. The previous version rendered the *first page that
mentioned* "Figure N.M" (often a prose page) and shipped the whole page,
including running header, page number, body text and the publisher watermark.

Now:

* a figure's page is the page holding its **caption block** -- a text block that
  begins with "Figure N.M" followed by a capitalised caption (or nothing). A
  body sentence such as "Figure 4.2 shows ..." is not a caption;
* only the figure itself is rendered: the cluster of vector drawings / images
  stacked directly above the caption, plus the caption, clipped away from the
  header and footer bands;
* a figure with no drawing/image above its caption is refused, not shipped.

Run once offline (needs PyMuPDF and the gitignored PDF, see BOOK_SOURCES.md):

    python apps/workbench_web/priv/book/extract_figures.py

The pure helpers (`is_caption`, `figure_clip`) have no PyMuPDF dependency and
are covered by `test_extract_figures.py` (stdlib `unittest`).
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

# Figures referenced from Sessions/Chapters `figures:`.
FIGURES = [
    "1.1", "2.1", "2.2", "3.1", "4.1", "4.2", "4.5",
    "5.1", "5.5", "6.1", "6.2", "7.1", "7.2", "7.5",
    "8.1", "8.3", "9.1", "9.2",
]

DPI = 200
PAD = 6.0            # points of margin around the cut
GAP = 40.0           # max vertical gap (pt) that still joins two graphic items
HEADER_BAND = 46.0   # running header / page number end at y~44 (graphics start below)
LABEL_MIN_Y = 38.0   # axis labels may sit just under the header (header text starts at y~34)
FOOTER_BAND = 630.0  # the publisher watermark starts at y~636
CAPTION_LINE = 11.0  # keep only the "Figure N.M" line, not the caption body
SIDE_MIN, SIDE_MAX = 40.0, 392.0  # text column of the 432pt-wide page

_CAPTION_TAIL = re.compile(r"^(?:\s*$|\s+[A-Z(“\"'‘])")


def _plain(text: str) -> str:
    """Normalise PDF text: nbsp and soft hyphen out, collapse spaces."""
    return text.replace("­", "").replace("\xa0", " ")


def is_caption(block_text: str, fig: str) -> bool:
    """True when `block_text` is the caption block of figure `fig` ("4.2")."""
    t = _plain(block_text).lstrip()
    m = re.match(r"Figure\s+" + re.escape(fig).replace(r"\.", r"\s*\.\s*") + r"(?![\d.])", t)
    if not m:
        return False
    return bool(_CAPTION_TAIL.match(t[m.end():]))


def figure_clip(caption, rects, page_rect, labels=()):
    """Clip box (x0, y0, x1, y1) for a figure.

    `caption`: caption block bbox; `rects`: bboxes of the page's drawings and
    images; `page_rect`: (x0, y0, x1, y1). Returns None when no graphic sits
    directly above the caption. `labels`: bboxes of short text blocks (axis
    labels) that extend the cut when they touch the cluster.
    """
    cx0, cy0, cx1, cy1 = caption
    usable = [
        r for r in rects
        if r[3] <= cy0 + 3 and r[1] >= HEADER_BAND and r[3] <= FOOTER_BAND
        and r[2] - r[0] > 0.5 and not (r[2] - r[0] > SIDE_MAX - SIDE_MIN and r[3] - r[1] < 1.5)
    ]
    top = cy0
    left, right = cx0, cx1
    joined = 0
    for r in sorted(usable, key=lambda r: -r[3]):
        if r[3] >= top - GAP:
            top = min(top, r[1])
            left, right = min(left, r[0]), max(right, r[2])
            joined += 1
    if joined == 0:
        return None
    for r in labels:
        if r[1] >= LABEL_MIN_Y and r[3] <= cy0 and r[3] >= top - 6 and r[1] < top:
            top = r[1]
            left, right = min(left, r[0]), max(right, r[2])
    x0 = max(SIDE_MIN, left - PAD)
    x1 = min(SIDE_MAX, right + PAD)
    y0 = max(LABEL_MIN_Y, top - PAD)
    y1 = min(FOOTER_BAND, cy0 + CAPTION_LINE + 2.0, cy1 + PAD, page_rect[3])
    return (x0, y0, x1, y1)


def find_pdf() -> Path:
    here = Path(__file__).resolve()
    for up in [here.parent] + list(here.parents):
        for name in ("book_9780262369978.pdf", "book.pdf"):
            candidate = up / name
            if candidate.exists():
                return candidate
    raise FileNotFoundError(
        "book_9780262369978.pdf not found. See BOOK_SOURCES.md at the repo "
        "root for how to supply the Parr/Pezzulo/Friston (2022) PDF locally. "
        "The book is CC BY-NC-ND from MIT Press; local copies are gitignored."
    )


def out_dir() -> Path:
    # apps/workbench_web/priv/book/ -> apps/workbench_web/priv/static/book/figures
    return Path(__file__).resolve().parent.parent / "static" / "book" / "figures"


def write_manifest(out: Path, manifest: dict) -> None:
    """`out/manifest.json`, LF line ends on every platform (it is committed)."""
    text = json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"
    (out / "manifest.json").write_text(text, encoding="utf-8", newline="\n")


def main() -> int:
    import fitz  # PyMuPDF

    doc = fitz.open(find_pdf())
    out = out_dir()
    out.mkdir(parents=True, exist_ok=True)
    zoom = fitz.Matrix(DPI / 72, DPI / 72)

    captions: dict[str, tuple[int, tuple, str]] = {}
    for pnum in range(doc.page_count):
        for b in doc[pnum].get_text("blocks"):
            for fig in FIGURES:
                if fig not in captions and is_caption(b[4], fig):
                    captions[fig] = (pnum, tuple(b[:4]), _plain(b[4]).strip())

    manifest, failed = {}, []
    for fig in FIGURES:
        if fig not in captions:
            failed.append(fig)
            print(f"  fig {fig}: no caption block found")
            continue
        pnum, bbox, text = captions[fig]
        page = doc[pnum]
        rects = [tuple(d["rect"]) for d in page.get_drawings()]
        rects += [tuple(i["bbox"]) for i in page.get_image_info()]
        labels = [tuple(b[:4]) for b in page.get_text("blocks") if len(b[4].strip()) <= 45]
        clip = figure_clip(bbox, rects, tuple(page.rect), labels)
        if clip is None:
            failed.append(fig)
            print(f"  fig {fig}: page {pnum + 1} has no drawing above the caption; refusing to ship a text page")
            continue
        pix = page.get_pixmap(matrix=zoom, clip=fitz.Rect(*clip), alpha=False)
        name = f"fig_{fig.replace('.', '_')}.png"
        pix.save(str(out / name))
        manifest[fig] = {
            "file": name,
            "page_index": pnum + 1,
            "clip": [round(v, 1) for v in clip],
            "dpi": DPI,
            "width": pix.width,
            "height": pix.height,
            "caption": text[:90],
        }
        print(f"  fig {fig}: pdf page {pnum + 1} -> {name} ({pix.width}x{pix.height})")

    write_manifest(out, manifest)
    doc.close()
    if failed:
        print("FAILED:", ", ".join(failed))
        return 1
    print("Done.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
