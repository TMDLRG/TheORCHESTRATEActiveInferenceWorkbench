#!/usr/bin/env node
// gen_captions.js -- build captions.srt / captions.vtt for shorts that have no
// spec (legacy 01-28) from the already-authored slide HTML + concat.txt timings.
// Spec-driven shorts (29-111) get theirs from gen.js. Existing files are kept
// unless --force is given.  Usage (repo root): node shorts/gen_captions.js [--force]
'use strict';
const fs = require('fs');
const path = require('path');
const { toSrt, toVtt } = require('./gen');

function slideText(html) {
  return html
    .replace(/<style[\s\S]*?<\/style>/gi, ' ')
    .replace(/<div class="foot"[\s\S]*?<\/div>/gi, ' ')
    .replace(/<br\s*\/?>/gi, ' ').replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/\s+/g, ' ').trim();
}
// Parse concat.txt into [{file, duration}]; a bare repeat of the last file (the
// legacy "hold" trick) has no duration of its own and is skipped.
function parseConcat(txt) {
  const out = [];
  const L = txt.split(/\r?\n/);
  for (let i = 0; i < L.length; i++) {
    const m = /^file '(.+)'/.exec(L[i]);
    if (!m) continue;
    const d = /^duration\s+([\d.]+)/.exec(L[i + 1] || '');
    if (d) out.push({ file: m[1], duration: parseFloat(d[1]) });
  }
  return out;
}

function captionsFor(dir) {
  const items = parseConcat(fs.readFileSync(path.join(dir, 'concat.txt'), 'utf8'));
  let t = 0; const cues = [];
  for (const it of items) {
    const html = path.join(dir, it.file.replace(/\.png$/, '.html'));
    const text = fs.existsSync(html) ? slideText(fs.readFileSync(html, 'utf8')) : '';
    if (text) cues.push({ start: t, end: t + it.duration, text });
    t += it.duration;
  }
  return cues;
}
module.exports = { captionsFor, parseConcat, slideText };

if (require.main === module) {
  const force = process.argv.includes('--force');
  const base = path.join(process.cwd(), 'blog-assets/shorts');
  let n = 0;
  for (const d of fs.readdirSync(base).sort()) {
    const dir = path.join(base, d);
    if (!fs.existsSync(path.join(dir, 'concat.txt'))) continue;
    if (!force && fs.existsSync(path.join(dir, 'captions.srt')) && fs.existsSync(path.join(dir, 'captions.vtt'))) continue;
    const cues = captionsFor(dir);
    fs.writeFileSync(path.join(dir, 'captions.srt'), toSrt(cues));
    fs.writeFileSync(path.join(dir, 'captions.vtt'), toVtt(cues));
    n++;
  }
  console.log(`wrote captions for ${n} short(s)`);
}
