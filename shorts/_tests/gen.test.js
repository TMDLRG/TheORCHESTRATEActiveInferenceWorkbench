'use strict';
// Regression tests for GitHub issues #77 / #144 / #39 (shorts pipeline).
// Run: node --test shorts/_tests/
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');
const { tmpRoot, write, run } = require('./helpers');

const lines = (s) => s.split(/\r?\n/);

// ---- gen.js ----
function genFixture(spec) {
  const root = tmpRoot();
  write(root, 'blog-assets/shorts/01/slides/_base.css', 'body{}');
  write(root, 'blog-assets/series-01/01-a.png', 'x');
  write(root, 'blog-assets/abstractionists/omega-home.png', 'x');
  write(root, 'spec.json', JSON.stringify(spec));
  const r = run('gen.js', ['spec.json'], root);
  assert.strictEqual(r.status, 0, r.stderr + r.stdout);
  return root;
}
const baseSpec = (n, shot, extra) => Object.assign({
  n, kicker_main: 'k', foot: 'f', hook_headline: 'H', hook_sub: 's',
  slides: [
    { kind: 'text', headline: 'one' },
    { kind: 'image', label: 'shot', screenshot: shot, kicker: 'k', headline: 'Img', coral: 'Next 10 shorts' },
  ],
  durations: [4, 5, 6, 7],
}, extra || {});

test('gen.js writes the CTA exactly once per concat.txt', () => {
  const root = genFixture(baseSpec(29, '../../series-01/01-a.png'));
  const c = lines(fs.readFileSync(path.join(root, 'blog-assets/shorts/29/concat.txt'), 'utf8'));
  assert.strictEqual(c.filter(l => /slide-04-cta/.test(l)).length, 1);
});

test('gen.js renders authored coral text on image slides', () => {
  const root = genFixture(baseSpec(29, '../../series-01/01-a.png'));
  const html = fs.readFileSync(path.join(root, 'blog-assets/shorts/29/slides/slide-03-shot.html'), 'utf8');
  assert.match(html, /Next 10 shorts/);
});

test('gen.js image src resolves from the slide directory (all path forms)', () => {
  for (const shot of ['../../series-01/01-a.png', '01-a.png', '../../abstractionists/omega-home.png', 'omega-home.png']) {
    const root = genFixture(baseSpec(29, shot));
    const dir = path.join(root, 'blog-assets/shorts/29/slides');
    const html = fs.readFileSync(path.join(dir, 'slide-03-shot.html'), 'utf8');
    const src = /<img[^>]*src="([^"]+)"/.exec(html)[1];
    assert.ok(fs.existsSync(path.resolve(dir, src)), `${shot} -> ${src} does not resolve`);
  }
});

test('gen.js counter shows N / 100 for the arc and N / 111 for bonus shorts', () => {
  const a = genFixture(baseSpec(29, '01-a.png'));
  assert.match(fs.readFileSync(path.join(a, 'blog-assets/shorts/29/slides/slide-04-cta.html'), 'utf8'), /29 \/ 100/);
  const b = genFixture(baseSpec(104, '01-a.png'));
  assert.match(fs.readFileSync(path.join(b, 'blog-assets/shorts/104/slides/slide-04-cta.html'), 'utf8'), /104 \/ 111/);
});

test('gen.js emits .srt and .vtt captions from the authored text, timed by durations', () => {
  const root = genFixture(baseSpec(29, '01-a.png'));
  const srt = fs.readFileSync(path.join(root, 'blog-assets/shorts/29/captions.srt'), 'utf8');
  const vtt = fs.readFileSync(path.join(root, 'blog-assets/shorts/29/captions.vtt'), 'utf8');
  assert.match(srt, /00:00:00,000 --> 00:00:04,000/);
  assert.match(srt, /Next 10 shorts/);
  assert.match(vtt, /^WEBVTT/);
  assert.match(vtt, /00:00:04\.000 --> 00:00:09\.000/);
});

test('gen.js fails loudly for a screenshot that does not exist', () => {
  const root = tmpRoot();
  write(root, 'blog-assets/shorts/01/slides/_base.css', 'x');
  write(root, 'spec.json', JSON.stringify(baseSpec(29, 'nope.png')));
  const r = run('gen.js', ['spec.json'], root);
  assert.notStrictEqual(r.status, 0);
});
