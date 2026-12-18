# Book Sources

This suite cites three books. **None of the book source files are tracked in git.** Contributors supply their own local copies; the repo's runtime does not require the originals — only the excerpts under `active_inference/apps/workbench_web/priv/book/` (already committed with attribution).

If you are developing on this repo and want the book files alongside the code, drop them at the paths below. They are already listed in [.gitignore](.gitignore) so git will not re-track them.

---

## 1. THE ORCHESTRATE METHOD™ — Systematic Prompting for Professional AI Outputs

- **Author:** Michael Polzin
- **Publisher:** Action Based Consulting, Inc.
- **ISBN:** 9798274456920
- **Year:** 2025
- **Where to buy:** https://www.amazon.com/ORCHESTRATE-Prompting-Professional-AI-Outputs-ebook/dp/B0G2B9LG6V
- **Local-only path (gitignored):** `THE ORCHESTRATE METHOD.txt` at repo root
- **What the suite uses:** the O-R-C-H-E-S-T-R-A-T-E framework *by name*, applied to every shipped system prompt and saved prompt. The suite **does not** reproduce chapter prose, examples, or tables from the book.

## 2. LEVEL UP — The AI Usage Maturity Model

- **Author:** Michael Polzin
- **Publisher:** Action Based Consulting, Inc.
- **ISBN:** 9798251618921
- **Year:** 2026
- **Where to buy:** https://www.amazon.com/Level-Usage-Maturity-Model-Excellence-ebook/dp/B0GS4WDVFZ
- **Local-only path (gitignored):** `LEVEL_UP_KDP_Interior.pdf` at repo root
- **What the suite uses:** the AI-UMM 6-level naming (Curious Dabbler, Skeptical Supervisor, Quality Controller, Team Lead, Strategic Director, Amplified Human) as brand overlay and path-mapping orientation. The suite **does not** ship the assessment instrument or chapter prose.

## 3. Active Inference — The Free Energy Principle in Mind, Brain, and Behavior

- **Authors:** Thomas Parr, Giovanni Pezzulo, Karl J. Friston
- **Publisher:** MIT Press
- **ISBN:** 9780262369978
- **Year:** 2022
- **License:** Creative Commons **CC BY-NC-ND 4.0** — attribution required, non-commercial, no derivatives
- **Where to obtain:** https://mitpress.mit.edu/9780262045353/active-inference/ (also available as a free PDF from the publisher under the CC license)
- **Local-only path (gitignored):** `book_9780262369978.pdf` + `book_9780262369978 (1).txt` at repo root
- **What the suite uses:** the equations, chapter structure, and session decomposition from the book drive the entire learning system. The extracted files under `active_inference/apps/workbench_web/priv/book/chapters/*.txt` and `.../sessions/*.txt` (plus the chapter text and page figures under `priv/static/book/`) *are committed* as attributed excerpts (sentences as written, layout cleaned up) for non-commercial educational use; attribution ships in the root `NOTICE` and in a `NOTICE.md` beside each directory. The audio episodes under `priv/static/book/audio` are different: they are scripted, synthetic-voice discussions *about* the chapters, not a reading of the text (see [docs/BOOK_AUDIO_PROVENANCE.md](docs/BOOK_AUDIO_PROVENANCE.md)). CC BY-NC-ND forbids distributing *adapted* material, and whether those episodes count as adaptation is a legal question this repository does not settle — **have counsel review before any commercial or wider distribution.** The original full-text PDF/TXT is not needed at runtime and is therefore not tracked.

---

## Why the Polzin books are gitignored

THE ORCHESTRATE METHOD™ and LEVEL UP are **commercial works** copyrighted by Michael Polzin and published via Action Based Consulting, Inc. This suite is otherwise open source and does not have redistribution rights to the book interiors. We cite, credit, and *apply* the frameworks those books describe; we do not redistribute them.

## Copyright-safe authoring rule (applies to ALL prompts, docs, cookbook cards)

**APPLY the frameworks, NEVER reproduce book prose.**

- ✅ Name the 11 ORCHESTRATE letters and their sub-frameworks (O = Objective / SMART, R = Role / PRO, etc.).
- ✅ Name the AI-UMM 6 levels and their personas.
- ✅ Apply the framework *structure* to a prompt, page, or recipe.
- ✅ Cite the books with title, author, ISBN, and purchase link.
- ❌ Do not paste paragraphs, chapter text, tables, worksheets, or multi-sentence examples from the books.
- ❌ Do not include the book source files (.txt / .pdf) in git.
- ✅ For Active Inference (CC BY-NC-ND), attributed excerpts in `priv/book/`, marked as modified, are committed with a NOTICE. The project's own explanatory texts and audio episodes are new works about the book's ideas, not excerpts; they are described honestly in `NOTICE` and `docs/BOOK_AUDIO_PROVENANCE.md`.

This rule is enforced by `python scripts/release_gate.py` (run in CI and before tagging): it fails if a protected book source is tracked, if any tracked file, whatever its extension, contains a verbatim 12-word run from the Polzin books (`scripts/release_gate_fingerprints.txt` holds a 64-bit hash of every 12-word window of the books, never prose; the named Active Inference excerpt files are the one exception), if a PDF, e-book, office document or archive is tracked (the gate cannot read inside them), if NOTICE/attribution is missing, or if a document or app page describes the Active Inference excerpts in words that contradict NOTICE, which says they are excerpts MODIFIED from the publisher's layout with the authors' sentences unchanged (the phrases refused are listed in `scripts/release_gate.py`: `WORDING_FORBIDDEN`, and, in the licence notes, the word for not modified). Until December 2026 the gate kept one window in four, so a single copied 12-word run was caught about a quarter of the time (#118). Regenerate the fingerprints from local copies with `python scripts/release_gate.py --build-fingerprints <book.txt>...`; for a PDF book, extract its text first (the current list was built from `THE ORCHESTRATE METHOD.txt` and from the LEVEL UP PDF read with PyMuPDF and with `pdftotext`).

**Open question, pending the owner's decision (not settled by code):** whether CC BY-NC-ND 4.0, whose NoDerivatives term covers adapted material, permits the committed excerpts (page layout modified), the page figures and the synthetic-voice discussion episodes as this repository and its Docker image distribute them, and whether a given use is non-commercial. The gate checks only that the wording is consistent and attribution is present; it does not and cannot decide the licence question.

---

## History note

An earlier version of this note said the three books were previously tracked in git and so remain in old commits. Checked on 2026-12-12 across all refs of this repository: no commit adds or touches any of the five protected source paths (`THE ORCHESTRATE METHOD.txt`, `LEVEL_UP_KDP_Interior.pdf`, `book_9780262369978.pdf`, `book_9780262369978 (1).txt`, `book_9780262369978.txt`), and no commit contains a large PDF/TXT/EPUB blob. If a different local clone has older history, check it separately (`git log --all -- <path>`); purging history would be a separate `git filter-repo` operation not covered here.
