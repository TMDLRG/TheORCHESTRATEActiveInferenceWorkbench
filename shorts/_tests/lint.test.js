'use strict';
// Lint behaviour + "the committed repo is clean" guard (issues #77/#144/#39).
const test = require('node:test');
const assert = require('node:assert');
const { lint } = require('../lint');
const { tmpRoot, write, REPO } = require('./helpers');

function okShort(root, n) {
  const d = `blog-assets/shorts/${n}`;
  write(root, `${d}/concat.txt`, "file 'slides/slide-01-hook.png'\nduration 4\n");
  write(root, `${d}/slides/slide-01-hook.html`, '<html><img src="../../../series-01/a.png"></html>');
  write(root, `${d}/captions.srt`, '1\n00:00:00,000 --> 00:00:04,000\nhi\n');
  write(root, `${d}/captions.vtt`, 'WEBVTT\n');
  write(root, `shorts/specs/${n}.json`, '{}');
  write(root, 'blog-assets/series-01/a.png', 'x');
}

test('committed shorts tree passes lint (dup ids, missing assets, captions, image paths)', () => {
  assert.deepStrictEqual(lint(REPO), []);
});

test('lint accepts a well-formed short', () => {
  const root = tmpRoot(); okShort(root, 29);
  assert.deepStrictEqual(lint(root), []);
});

test('lint flags duplicate queue ids', () => {
  const root = tmpRoot(); okShort(root, 29);
  write(root, 'shorts/queue.json', JSON.stringify([{ n: 29, status: 'pending' }, { n: 29, status: 'pending' }]));
  assert.ok(lint(root).some(e => /duplicate id 29/.test(e)));
});

test('lint flags unresolved image paths', () => {
  const root = tmpRoot(); okShort(root, 29);
  write(root, 'blog-assets/shorts/29/slides/slide-01-hook.html', '<html><img class="bad" src="../../series-01/a.png"></html>');
  assert.ok(lint(root).some(e => /does not resolve/.test(e)));
});

test('lint flags caption-less shorts and missing slide HTML', () => {
  const root = tmpRoot(); okShort(root, 29);
  const fs = require('fs'); const path = require('path');
  fs.unlinkSync(path.join(root, 'blog-assets/shorts/29/captions.vtt'));
  fs.unlinkSync(path.join(root, 'blog-assets/shorts/29/slides/slide-01-hook.html'));
  const e = lint(root);
  assert.ok(e.some(x => /captions\.vtt missing/.test(x)));
  assert.ok(e.some(x => /slide-01-hook\.html is missing/.test(x)));
});

test('lint flags a post-28 short with no spec', () => {
  const root = tmpRoot(); okShort(root, 30);
  require('fs').unlinkSync(require('path').join(root, 'shorts/specs/30.json'));
  assert.ok(lint(root).some(e => /no shorts\/specs\/30\.json/.test(e)));
});
