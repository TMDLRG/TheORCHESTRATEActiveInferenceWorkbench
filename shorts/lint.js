#!/usr/bin/env node
// lint.js -- integrity checks for the shorts pipeline (run from the repo root):
//   node shorts/lint.js
// Fails (exit 1) on: duplicate/missing queue ids, missing slide/concat assets,
// <img> sources that do not resolve, shorts without captions, and shorts 29+
// without a spec.
'use strict';
const fs = require('fs');
const path = require('path');

function lint(root) {
  root = root || process.cwd();
  const errors = [];
  const err = (m) => errors.push(m);
  const exists = (p) => fs.existsSync(path.join(root, p));

  let allow = { missing_images: [], legacy_without_spec: { range: [0, 0] } };
  if (exists('shorts/known_missing_assets.json')) {
    allow = JSON.parse(fs.readFileSync(path.join(root, 'shorts/known_missing_assets.json'), 'utf8'));
  }
  const allowed = new Map((allow.missing_images || []).map(a => [`${a.slide}|${path.basename(a.image)}`, a]));
  const usedAllow = new Set();
  const [legLo, legHi] = allow.legacy_without_spec.range;

  // ---- queue ----
  if (exists('shorts/queue.json')) {
    const q = JSON.parse(fs.readFileSync(path.join(root, 'shorts/queue.json'), 'utf8'));
    const seen = new Map();
    for (const e of q) seen.set(e.n, (seen.get(e.n) || 0) + 1);
    for (const [n, c] of seen) if (c > 1) err(`queue.json: duplicate id ${n} (${c} entries)`);
    const valid = new Set(['pending', 'scheduled', 'uploading', 'live', 'failed']);
    for (const e of q) {
      if (!valid.has(e.status)) err(`queue.json: #${e.n} has invalid status "${e.status}"`);
      if (e.status === 'scheduled' && !e.schedule_id) err(`queue.json: #${e.n} is scheduled without schedule_id`);
      if (e.status === 'live' && !e.video_id) err(`queue.json: #${e.n} is live without video_id`);
    }
  }

  // ---- shorts ----
  const base = 'blog-assets/shorts';
  const dirs = exists(base) ? fs.readdirSync(path.join(root, base)).filter(d => /^\d+$/.test(d)).sort() : [];
  for (const d of dirs) {
    const n = parseInt(d, 10);
    const dir = `${base}/${d}`;
    if (!exists(`${dir}/concat.txt`)) { err(`${dir}: concat.txt missing`); continue; }
    const concat = fs.readFileSync(path.join(root, dir, 'concat.txt'), 'utf8');
    const files = [...concat.matchAll(/^file '(.+)'/gm)].map(m => m[1]);
    for (const f of new Set(files)) {
      const html = f.replace(/\.png$/, '.html');
      if (!exists(`${dir}/${html}`)) err(`${dir}: concat references ${f} but ${html} is missing`);
    }
    // images referenced from slides
    const sd = path.join(root, dir, 'slides');
    if (fs.existsSync(sd)) {
      for (const f of fs.readdirSync(sd).filter(x => x.endsWith('.html'))) {
        const html = fs.readFileSync(path.join(sd, f), 'utf8');
        for (const m of html.matchAll(/<img[^>]*\ssrc="([^"]+)"/g)) {
          const src = m[1];
          if (/^(https?:|data:)/.test(src)) continue;
          const abs = path.resolve(sd, src);
          if (fs.existsSync(abs)) continue;
          const rel = path.relative(root, abs).split(path.sep).join('/');
          const key = `${dir}/slides/${f}|${path.basename(rel)}`;
          if (allowed.has(key)) usedAllow.add(key);
          else err(`${dir}/slides/${f}: image "${src}" does not resolve`);
        }
      }
    }
    // captions
    for (const ext of ['srt', 'vtt']) {
      const p = `${dir}/captions.${ext}`;
      if (!exists(p) || fs.statSync(path.join(root, p)).size === 0) err(`${dir}: captions.${ext} missing or empty`);
    }
    // spec
    if (!(n >= legLo && n <= legHi) && !exists(`shorts/specs/${n}.json`)) err(`${dir}: no shorts/specs/${n}.json`);
  }
  for (const [key, a] of allowed) {
    if (exists(a.image)) err(`known_missing_assets.json: ${a.image} now exists -- remove the stale allow entry`);
    else if (!usedAllow.has(key)) err(`known_missing_assets.json: entry ${key} no longer matches any slide`);
  }
  return errors;
}

module.exports = { lint };
if (require.main === module) {
  const errors = lint(process.cwd());
  if (errors.length) {
    console.error(errors.map(e => '  ' + e).join('\n'));
    console.error(`shorts lint: ${errors.length} problem(s)`);
    process.exit(1);
  }
  console.log('shorts lint: OK');
}
