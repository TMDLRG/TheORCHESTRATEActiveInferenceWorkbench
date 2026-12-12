#!/usr/bin/env node
// fix_image_paths.js -- rewrite <img src> in already-generated slide HTML so it
// resolves from the slide's own directory (legacy shorts 01-28 have no spec to
// regenerate from). Screenshots that do not exist anywhere are reported and left
// untouched. Usage (repo root): node shorts/fix_image_paths.js
'use strict';
const fs = require('fs');
const path = require('path');
const { resolveImage } = require('./gen');

const root = process.cwd();
const base = path.join(root, 'blog-assets/shorts');
let fixed = 0; const missing = [];
for (const d of fs.readdirSync(base)) {
  const sd = path.join(base, d, 'slides');
  if (!fs.existsSync(sd)) continue;
  for (const f of fs.readdirSync(sd).filter(x => x.endsWith('.html'))) {
    const p = path.join(sd, f);
    const html = fs.readFileSync(p, 'utf8');
    const out = html.replace(/(<img[^>]*\ssrc=")([^"]+)(")/g, (m, a, src, c) => {
      if (/^(https?:|data:)/.test(src)) return m;
      if (fs.existsSync(path.resolve(sd, src))) return m;
      try {
        const rel = resolveImage(src, `blog-assets/shorts/${d}/slides`, root);
        return a + rel + c;
      } catch (e) { missing.push(`${d}/slides/${f}: ${src}`); return m; }
    });
    if (out !== html) { fs.writeFileSync(p, out); fixed++; }
  }
}
console.log(`fixed ${fixed} slide(s)`);
missing.forEach(m => console.log('  MISSING SOURCE IMAGE: ' + m));
