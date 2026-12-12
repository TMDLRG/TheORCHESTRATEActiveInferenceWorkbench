import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { loadLab, LAB_DIR } from './harness.mjs';

const FILE = 'cbt_module_01_surprise.html';
const open = () => { const lab = loadLab(FILE); assert.deepEqual(lab.errors, []); return lab; };

test('#132 prediction gate: reveal controls do nothing until a real lock (mouse, keyboard, Enter)', () => {
  const lab = open();
  const pairBtns = lab.el('imp-test').querySelectorAll('button');
  assert.ok(pairBtns.length >= 5);
  // every control in the locked block is genuinely disabled (not just pointer-events:none) ...
  for (const b of pairBtns) assert.ok(b.disabled, `locked control ${b.id || b.getAttribute('data-pair')} must be disabled`);
  // ... and even a synthetic click/keyboard activation reveals nothing
  lab.fire('imp-all', 'click');
  for (const b of pairBtns.filter(x => x.getAttribute('data-pair'))) b.click();
  assert.equal(lab.html('imp-results'), '', 'no result tables before the lock');
  assert.equal(lab.el('imp-test').getAttribute('aria-disabled'), 'true');
  assert.match(lab.html('pred-lock'), /Lock in my prediction/);
});

test('#132 prediction gate: lock requires all three picks; after lock the tests run and inputs freeze', () => {
  const lab = open();
  lab.fire('pred-lock', 'click');
  assert.notEqual(lab.el('pred-err').style.display, 'none');
  assert.equal(lab.html('imp-results'), '');
  lab.set('pred-a', 'survive'); lab.set('pred-b', 'die'); lab.set('pred-conf', 'med');
  lab.fire('pred-lock', 'click');
  assert.match(lab.text('pred-lock'), /locked/i);
  assert.ok(lab.el('pred-a').disabled && lab.el('pred-b').disabled && lab.el('pred-conf').disabled, 'inputs disabled after lock');
  for (const b of lab.el('imp-test').querySelectorAll('button')) assert.ok(!b.disabled, 'unlocked control enabled');
  lab.fire('imp-all', 'click');
  assert.equal((lab.html('imp-results').match(/<table/g) || []).length, 3);
});

const pickWordAndCommit = (lab, n) => {
  lab.el('build-words').querySelectorAll('button[data-word]')[0].click();
  lab.set('build-count', String(n)); lab.fire('build-go', 'click');
};

test('#132 certainty case: 10 of 10 does not leave section 4 with an empty readout', () => {
  const lab = open();
  pickWordAndCommit(lab, 10);
  assert.match(lab.html('build-out'), /certain|strictly between 0 and 1|never/i, 'section 1.5 explains the edge case');
  const handed = parseFloat(lab.el('door-p').value);
  assert.ok(handed > 0 && handed < 1, `value handed to section 4 must be a valid probability, got ${lab.el('door-p').value}`);
  lab.fire('door-go', 'click');
  assert.ok(lab.html('door-out').length > 50, 'section 4 readout is not empty');
  // typing the edge values by hand also gives an explicit, non-empty message
  for (const v of ['1', '0']) {
    lab.set('door-p', v); lab.fire('door-go', 'click');
    assert.match(lab.text('door-err') + lab.html('door-out'), /strictly between 0 and 1/);
    assert.match(lab.text('door-err') + lab.html('door-out'), /certain|surprised|infinite|∞|Rule 1/i);
  }
});

test('#132 the halving ladder never prints -log2(0) for a tiny positive p', () => {
  const lab = open();
  lab.set('lad-input', '0.0004'); lab.fire('lad-input', 'input');
  assert.ok(!/log₂\(0\)/.test(lab.html('lad-head')), 'head: ' + lab.html('lad-head'));
  assert.match(lab.html('lad-head'), /0\.0004/);
  assert.ok(!/p = 0 /.test(lab.html('lad-note')), 'note: ' + lab.html('lad-note'));
});

test('#132 "hash-locked F0" claim is replaced by a pinned, test-checked fixture', () => {
  const lab = open();
  assert.ok(!/hash-locked|Gate F0 sealed|Sealed reference in the release gate/.test(lab.src), 'unverifiable claim removed');
  const fixture = JSON.parse(fs.readFileSync(path.join(LAB_DIR, '_baselines', 'CBT_M1.golden.json'), 'utf8'));
  assert.equal((-Math.log(fixture.evidence)).toFixed(10), fixture.surprisal_nats, 'fixture is the true -ln(0.69)');
  assert.ok(lab.src.includes(fixture.surprisal_nats), 'the page shows the pinned value');
  assert.ok(lab.src.includes('CBT_M1.golden.json'), 'the page names its fixture');
  lab.fire('gold-go', 'click');
  assert.equal(lab.text('gold-you'), fixture.surprisal_nats);
});
