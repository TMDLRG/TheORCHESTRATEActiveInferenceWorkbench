"""The copyright release gate must actually fail on violations (#118)."""
from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import release_gate as gate  # scripts/ is on sys.path via conftest

PROTECTED = (
    "the quick brown fox jumps over the lazy dog while seven calm herons "
    "drift beneath a silver evening sky and nobody notices the tide"
)


def _repo(tmp_path: Path) -> Path:
    subprocess.run(["git", "init", "-q"], cwd=tmp_path, check=True)
    (tmp_path / "NOTICE").write_text("CC BY-NC-ND 4.0 Parr Pezzulo Friston Apache")
    (tmp_path / "Dockerfile").write_text("COPY LICENSE NOTICE /licenses/\n")
    return tmp_path


def _add(root: Path, rel: str, text: str):
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text)
    subprocess.run(["git", "add", rel], cwd=root, check=True)


def test_clean_repo_passes(tmp_path):
    root = _repo(tmp_path)
    _add(root, "docs/ok.md", "entirely original wording about active inference")
    assert gate.check(root, fingerprints=gate.fingerprints_of(PROTECTED)) == []


def test_verbatim_protected_sentence_is_caught(tmp_path):
    root = _repo(tmp_path)
    _add(root, "docs/leak.md", "Intro.\n\n" + PROTECTED.upper() + "\n")  # case-insensitive
    problems = gate.check(root, fingerprints=gate.fingerprints_of(PROTECTED))
    assert any("docs/leak.md" in p for p in problems)


def test_tracked_book_source_is_caught(tmp_path):
    root = _repo(tmp_path)
    _add(root, "THE ORCHESTRATE METHOD.txt", "x")
    assert any("protected book source" in p for p in gate.check(root, fingerprints=set()))


def test_missing_notice_beside_extracts_is_caught(tmp_path):
    root = _repo(tmp_path)
    _add(root, "active_inference/apps/workbench_web/priv/book/chapters/ch01.txt", "text")
    assert any("without a NOTICE.md" in p for p in gate.check(root, fingerprints=set()))


def test_real_repo_passes_the_gate():
    fps = gate.load_fingerprints()
    assert len(fps) > 1000, "fingerprint list must be populated"
    assert gate.check(fingerprints=fps) == []


# ------------------------------------------------------------------ #329
# PROTECTED is made-up text: no book text belongs in fixtures.


def _add_bytes(root: Path, rel: str, data: bytes):
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)
    subprocess.run(["git", "add", "-f", rel], cwd=root, check=True)


def _problems(root: Path, rel: str):
    return [p for p in gate.check(root, fingerprints=gate.fingerprints_of(PROTECTED)) if p.startswith(rel + ":")]


@pytest.mark.parametrize("rel,data", [
    ("docs/notes.tex", PROTECTED.encode()),
    ("docs/notes.rst", PROTECTED.encode()),
    ("docs/table.csv", PROTECTED.encode()),
    ("docs/NOTES", PROTECTED.encode()),
    ("docs/wide.dat", PROTECTED.encode("utf-16")),
    ("docs/wide-no-bom.dat", PROTECTED.encode("utf-16-le")),
    ("docs/padded.bin", b"\x00\x01\x02 " + PROTECTED.encode()),
    ("docs/fake.onnx", PROTECTED.encode()),
    ("active_inference/apps/workbench_web/priv/book/extra.txt", PROTECTED.encode()),
])
def test_protected_text_is_found_whatever_the_file_is_called(tmp_path, rel, data):
    root = _repo(tmp_path)
    _add_bytes(root, rel, data)
    assert any("12-word window" in p for p in _problems(root, rel))


@pytest.mark.parametrize("rel,data", [
    ("docs/interior.pdf", b"%PDF-1.7 compressed"),
    ("docs/book-final.epub", b"PK\x03\x04 compressed"),
    ("docs/draft.docx", b"PK\x03\x04 compressed"),
    ("docs/renamed.dat", b"%PDF-1.7 compressed"),
    ("docs/bundle.bin", b"\x1f\x8b\x08 compressed"),
    ("active_inference/apps/workbench_web/priv/book/all.pdf", b"%PDF-1.7"),
])
def test_tracked_documents_and_archives_are_refused(tmp_path, rel, data):
    root = _repo(tmp_path)
    _add_bytes(root, rel, data)
    assert any("cannot be checked" in p for p in _problems(root, rel))


def test_pictures_sound_and_models_are_not_flagged(tmp_path):
    root = _repo(tmp_path)
    for rel, data in [("a.png", b"\x89PNG\r\n\x1a\n\x00"), ("b.mp3", b"ID3\x04\x00"), ("c.onnx", b"\x08\x07\x00")]:
        _add_bytes(root, rel, data)
        assert _problems(root, rel) == []


# ------------------------------------------------------------------ #118 leftovers
# The gate kept one 12-word window in four, so a single copied 12-word run was caught
# about a quarter of the time, while BOOK_SOURCES.md says any 12-word run fails.
LONG = " ".join(f"word{i} filler{i % 7}" for i in range(400))  # made-up text, 800 words


def test_every_copied_12_word_run_is_caught(tmp_path):
    root = _repo(tmp_path)
    fps = gate.fingerprints_of(LONG)
    words = LONG.split()
    missed = []
    for start in range(0, len(words) - 12, 7):
        run = " ".join(words[start : start + 12])
        if not (gate.fingerprints_of("intro. " + run + " outro.") & fps):
            missed.append(start)
    assert missed == []


def test_fingerprints_are_64_bit_and_cover_every_window():
    fps = gate.fingerprints_of(LONG)
    assert len(fps) == len(LONG.split()) - 11
    assert all(len(f) == 16 for f in fps)
    shipped = gate.load_fingerprints()
    assert shipped and all(len(f) == 16 for f in shipped)


# The gate did not look at licence wording (#118, #319): NOTICE says the excerpts are
# modified, but other files called them verbatim, derivative or unmodified.
@pytest.mark.parametrize("rel,text", [
    ("README.md", "The pre-committed verbatim excerpts in priv/book are enough."),
    ("BRANDING.md", "Uses the attributed verbatim excerpts in priv/book."),
    ("active_inference/apps/workbench_web/lib/workbench_web/live/guide_live/credits.ex", "Derivative extracts from the book."),
    ("docs/notes.md", "They are CC BY-NC-ND compliant derivatives."),
    ("BOOK_SOURCES.md", "The extracts are unmodified copies of the book."),
])
def test_inconsistent_licence_wording_fails(tmp_path, rel, text):
    root = _repo(tmp_path)
    _add(root, rel, text)
    assert any(p.startswith(rel + ":1:") and "modified" in p for p in gate.check(root, fingerprints=set()))


def test_notice_must_say_the_excerpts_are_modified(tmp_path):
    root = _repo(tmp_path)
    _add(root, "active_inference/apps/workbench_web/priv/book/chapters/ch01.txt", "text")
    _add(root, "active_inference/apps/workbench_web/priv/book/NOTICE.md", "attribution")
    assert any("MODIFIED" in p for p in gate.check(root, fingerprints=set()))
    (root / "NOTICE").write_text("CC BY-NC-ND 4.0 excerpts, MODIFIED from the publisher's layout")
    assert gate.check(root, fingerprints=set()) == []
