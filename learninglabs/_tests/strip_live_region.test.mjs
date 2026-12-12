import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// #269 (standalone labs): the sticky status strip re-renders every tick, so it must not be a live region.
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
for (const f of ['active_inference_pomdp_machine.html', 'BayesChips.html', '_shell/shell.js']) {
  test(`${f}: the per-tick strip is not role=status / aria-live`, () => {
    const src = fs.readFileSync(path.join(ROOT, f), 'utf8');
    assert.doesNotMatch(src, /strip\.setAttribute\('aria-live'/);
    assert.doesNotMatch(src, /strip\.setAttribute\('role', 'status'\)/);
    assert.match(src, /lsAnnounce/);
    assert.match(src, /1500\)/, 'announcement is debounced');
  });
}
