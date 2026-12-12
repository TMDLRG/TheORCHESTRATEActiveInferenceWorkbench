"""The overlap measurement used for the book-audio provenance note (#118)."""
from __future__ import annotations

import book_overlap_check as boc

BOOK = (
    "Free energy is a quantity that bounds the surprise of sensory observations under a model. "
    "Organisms that persist must keep their sensory states within characteristic bounds over time. "
    "A prior preference encodes which outcomes the agent expects to encounter when it acts well. "
)


def test_verbatim_copy_is_detected():
    res = boc.measure(BOOK, [BOOK], top=1)
    assert res["verbatim_8word_pct"] > 90
    assert res["sentence_ge_0_8_pct"] > 90
    assert res["top_pairs"][0][0] > 0.9


def test_unrelated_text_has_no_overlap():
    other = (
        "Seven calm herons drift beneath a silver evening sky while the tide turns slowly "
        "toward the distant harbour and nobody on the pier notices the change in light."
    )
    res = boc.measure(BOOK, [other])
    assert res["verbatim_8word_pct"] == 0
    assert res["sentence_ge_0_6_pct"] == 0


def test_reworded_text_is_not_flagged_as_verbatim():
    reworded = (
        "In this framework the bound on surprise is called free energy, and it is computed "
        "from observations together with the generative model that the system carries."
    )
    res = boc.measure(BOOK, [reworded])
    assert res["verbatim_8word_pct"] < 10
    assert res["sentence_ge_0_8_pct"] == 0


def test_vtt_timestamps_and_cue_numbers_are_ignored(tmp_path):
    f = tmp_path / "a.vtt"
    f.write_text("WEBVTT\n\n1\n00:00:00.000 --> 00:00:04.000\nHello there friend\n", encoding="utf-8")
    assert "-->" not in boc.vtt_text(f)
