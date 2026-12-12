# Short specs

`NN.json` drives `node shorts/gen.js shorts/specs/NN.json` (slides, `concat.txt`,
`captions.srt`, `captions.vtt`). Specs exist for shorts **29-111**.

Shorts **01-28 have no spec** and none can be backfilled: they were authored
before `gen.js` existed (hand-written slide HTML; short 01 via
`blog-assets/shorts/01/slides/make_slides.sh`) and the generator inputs were
never committed. For those, the committed `blog-assets/shorts/NN/slides/*.html`
plus `concat.txt` are the source of truth; `shorts/gen_captions.js` derives their
captions and `shorts/fix_image_paths.js` repairs image paths. `shorts/lint.js`
(see `known_missing_assets.json`) encodes this exemption (range 1-28).

`screenshot` may be a bare file name or the legacy `../../series-01/x.png` form;
`gen.js` resolves it under `blog-assets/series-01/` or `blog-assets/abstractionists/`.
