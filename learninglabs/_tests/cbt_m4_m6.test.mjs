import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const GOLDEN_M1 = 0.3710636814; // -ln(0.69), Module 1's sealed surprisal

test('#64 M4 does not call F(0.5)=0.944576 "Module 1\'s golden" (that is 0.371064 = -ln 0.69)', () => {
  const lab = loadLab('cbt_module_04_free_energy.html');
  assert.deepEqual(lab.errors, []);
  assert.ok(!/0\.944576<\/strong> is Module 1/.test(lab.src), 'misattributed golden');
  // the reveal text for the torn belief must attribute 0.371064 (not 0.944576) to Module 1
  const m = lab.src.match(/The loose, torn belief sits high[^"]*/);
  assert.ok(m, 'reveal sentence exists');
  assert.ok(!/0\.944576<\/strong> is Module 1/.test(m[0]));
  assert.match(m[0], /0\.371064/);
});

const F = b => b * (Math.log(b) - Math.log(0.63)) + (1 - b) * (Math.log(1 - b) - Math.log(0.06));

test('#131 M6 only says "ON the floor" when the displayed gap is 0 (0.000000), not across a 0.9090-0.9170 band', () => {
  const lab = loadLab('cbt_module_06_the_floor.html');
  assert.deepEqual(lab.errors, []);
  const results = {};
  for (const b of [0.5, 0.9, 0.905, 0.91, 0.912, 0.913, 0.914, 0.915, 0.917, 0.92]) {
    lab.set('fl-b', String(b)); lab.fire('fl-go', 'click');
    const html = lab.html('fl-verdict');
    results[b] = { on: /onfloor/.test(html), gap: lab.text('fl-vgap') };
  }
  // Soundness: whenever it claims "gap = 0" the printed gap really is 0.000000
  for (const [b, r] of Object.entries(results)) {
    if (r.on) assert.equal(r.gap, '0.000000', `b=${b} claims on-floor but gap prints ${r.gap}`);
  }
  assert.ok(results[0.913].on, 'the posterior (0.913) is on the floor');
  assert.ok(!results[0.91].on, `b=0.910 has gap ${results[0.91].gap} and must not be reported as "gap = 0"`);
  assert.ok(!results[0.917].on, `b=0.917 has gap ${results[0.917].gap} and must not be reported as "gap = 0"`);
  // sanity of the underlying numbers
  assert.ok(Math.abs(F(0.91) + Math.log(0.69)) > 1e-5);
});

test('#131 M6 hand-worked KL line is arithmetically correct', () => {
  const lab = loadLab('cbt_module_06_the_floor.html');
  const text = lab.src.replace(/<[^>]+>/g, '');
  const line = text.match(/KL\(0\.5‖0\.913\)[^\n]*/)[0];
  const rounded = 0.5 * Math.log(0.5 / 0.913) + 0.5 * Math.log(0.5 / 0.087);
  assert.ok(Math.abs(rounded - 0.573286) < 5e-7);
  const claimed = [...line.matchAll(/\d\.\d{6}/g)].map(m => parseFloat(m[0]));
  assert.ok(claimed.includes(0.573286), 'rounded-posterior KL 0.573286 is stated: ' + line);
  assert.ok(!/= 0\.573512, matching\s*exactly/.test(text), 'must not claim the rounded-posterior arithmetic equals 0.573512');
});
