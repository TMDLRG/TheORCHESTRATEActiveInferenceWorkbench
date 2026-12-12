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
