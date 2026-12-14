# Book audio: what it is, and what has and has not been established

Issue #118 asked whether the book material this repository ships raises a copyright
problem. This note records the facts that were checked so the question can be
answered with evidence, and lists what is still unknown. **It is not legal advice.**

## The source and its license

*Active Inference: The Free Energy Principle in Mind, Brain, and Behavior* (Parr,
Pezzulo, Friston; MIT Press, 2022; ISBN 9780262369978) is published open access.
Both the book's own copyright page and the MIT Press Direct open-access page
(`https://direct.mit.edu/books/oa-monograph/5299/Active-Inference-The-Free-Energy-Principle-in-Mind`,
copyright box seen by the repository owner on 2026-12-12) state
**Creative Commons Attribution-NonCommercial-NoDerivatives 4.0 International**
(CC BY-NC-ND 4.0), (c) 2022 MIT, open access edition funded by MIT Press Direct to Open.
Being free to download is not itself a license; the CC license is what permits sharing.

What the license text says
(<https://creativecommons.org/licenses/by-nc-nd/4.0/legalcode>):

* Section 2(a)(1)(A) grants the right to "reproduce and Share the Licensed
  Material, in whole or in part, for NonCommercial purposes only". Sharing
  excerpts is therefore within the grant.
* Section 2(a)(4) allows "technical modifications necessary" to use other media
  and formats, and says that "simply making modifications authorized by this
  Section 2(a) (4) never produces Adapted Material".
* Section 3(a)(1)(B) requires anyone sharing the material to "indicate if You
  modified the Licensed Material".
* Section 3(a)(1) ends: "You do not have permission under this Public License to
  Share Adapted Material." Section 1(a) defines Adapted Material as material
  derived from the original and modified "in a manner requiring permission"
  under copyright.
* NonCommercial (Section 1(h)) means "not primarily intended for or directed
  towards commercial advantage or monetary compensation".

So the license does not require copies to be untouched: it allows parts, and
requires changes to be indicated. It does not allow sharing an adaptation.
Copyright protects expression, not ideas, facts or equations.

## What this repository ships, by kind

| Material | How it was changed | Position |
|---|---|---|
| Chapter and session text under `priv/book/` and `priv/static/book/chapters/` | Split by chapter and section. Chapter opener pages (title, epigraph) left out; publisher watermark, running headers, page numbers, "Chapter N" lines and soft hyphens removed; form feeds, trailing spaces and repeated blank lines collapsed; PDF control bytes replaced by π or τ, or by □ where the glyph was unreadable | Modified excerpts, changes indicated, attributed, non-commercial. Our reading is that this is layout cleanup and not an adaptation; no lawyer has confirmed it |
| `priv/static/book/figures` | Cropped from the page and rendered to PNG; the "Figure N.M" line is kept, the rest of the caption is not | Same basis. The book carries only three credit-style lines, such as "Source: Parr and Friston 2018" (the authors' earlier work); no "reproduced with permission" notices were found |
| `priv/static/book/audio` (+ `captions/*.vtt`) | Scripted three-voice discussion episodes about the chapters, voiced with synthetic voices | **Not a reading of the text.** New works about the book's ideas; whether they are "Adapted Material" is not settled |
| Authored session texts / quizzes (`book/sessions.ex`) | The project's own explanations | New expression; measured below |

Text cleanup is in `WorkbenchWeb.Book.Chunker.clean/1`. On 2026-12-14 every
committed chapter and session file was compared with `clean/1` applied to the
line range in `priv/book/manifest.json` of a local copy of the book, and all
were identical, so the list above covers the changes made by this project. It
does not cover what the PDF-to-text conversion itself lost (equation layout in
particular).

## Evidence about the audio

* The source files are speaker-labelled blocks (`000_ALEX.wav`, `001_MAYA.wav`,
  `002_PRIYA.wav`, ...), and each episode's `manifest.json` lists a three-voice cast
  and a `source_ref` such as "Chapter 1, sections 1.1-1.3". The original files
  are local-only and gitignored.
* Length: the audio totals about 4.0 hours. A verbatim reading of the committed chapter text
  (about 81,500 words) at 150 words per minute would take about 9.1 hours.
* Measured with `scripts/book_overlap_check.py` against a local copy of the book
  (31 caption files, 31,057 words, 1,739 sentences):

| Measure | Result |
|---|---|
| 8-word runs shared with the book | 0.6% (mean per episode 0.7%, largest episode 4.6%) |
| 5-word runs shared with the book | 3.0% |
| Sentences at least 0.8 similar to their nearest book sentence | 0.4% |
| Sentences at least 0.6 similar | 2.0% |
| Median best sentence similarity (1.0 = identical) | 0.15 |

  A control (the verbatim chapter-1 extract against the book) scores about 73% on the same
  8-word measure, so the method does detect copying. The authored session texts in
  `sessions.ex` share 0.0% of 8-word runs.
* Reading the closest pairs: a handful of sentences are taken over almost word for word
  (for instance one of the book's worked examples, and a few one-line definitions);
  the typical case is a sentence-by-sentence paraphrase of the same idea in new wording.

## What has NOT been established

1. **Non-literal similarity.** Shared wording is low, but the episodes follow the
   chapters section by section and paraphrase closely in places. Whether that is
   only reuse of ideas or an adaptation of protected expression is a legal
   judgement this measurement cannot make.
2. **Who or what wrote the scripts, and with which tools.** The repository does not record it.
   The owner should write down: script author (human, model, or both), the speech
   engine and each voice's license (the cast names look like a speech model's built-in
   voices; some such models restrict commercial use), and the date.
3. **Third-party rights in the figures.** Only the book's own pages were checked, not
   each figure's original publication, and MIT Press's rights pages could not be fetched
   by the tooling used for this note (HTTP 403).

## Stated by the owner (2026-12-12)

* **Use is non-commercial.** The project owner states that no use of this project is
  commercial: no paid workshops, and nothing that charges for using this code.
  The NonCommercial term turns on whether a use is primarily directed toward
  commercial advantage; this is the fact that bears on it. It is the owner's statement,
  recorded here so it can be checked later, not a legal conclusion. If it ever stops
  being true (paid workshops, client work or a product built on the book material),
  revisit this note first.
* **The voices were generated locally** on the owner's own machine, so no cloud
  speech service's terms of use apply. The speech model's own license still travels with
  the model; the engine and version are still to be recorded (item 2 above).

## If it is ever in doubt

Remove or replace the audio first (it is the material furthest from the
original), or ask the rights holders for permission. Keep the text and figures
attributed, marked as modified, and non-commercial. Take legal review before any
commercial or wider distribution, as `BOOK_SOURCES.md` already says.

## Reproduce

```
python scripts/book_overlap_check.py --book path/to/book_9780262369978.pdf \
    --captions active_inference/apps/workbench_web/priv/static/book/captions [--top 5]
```

The book copy stays local; `--top` prints sentence pairs, which must not be pasted
into tracked files.
