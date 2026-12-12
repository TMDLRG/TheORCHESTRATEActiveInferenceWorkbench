import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'cbt_module_08_scale_to_a_brain.html';

test('#133 M8 tower and ceiling meter are exposed to assistive tech (no aria-hidden)', () => {
  const lab = loadLab(FILE);
  assert.deepEqual(lab.errors, []);
  assert.ok(lab.el('tw-tower').getAttribute('aria-hidden') !== 'true', 'tower must not be aria-hidden');
  const meter = lab.el('tw-meter');
  assert.ok(meter, 'meter has an id');
  assert.ok(meter.getAttribute('aria-hidden') !== 'true', 'meter must not be aria-hidden');
  assert.equal(meter.getAttribute('role'), 'meter');
  assert.ok(lab.el('tw-tower').getAttribute('aria-label'), 'tower is labelled');
});

test('#133 M8 meter value and tower summary follow the simulation', () => {
  const lab = loadLab(FILE);
  const meter = lab.el('tw-meter');
  const v0 = Number(meter.getAttribute('aria-valuenow'));
  assert.ok(Number.isFinite(v0) && v0 > 0 && v0 <= 100, 'valuenow: ' + meter.getAttribute('aria-valuenow'));
  assert.match(meter.getAttribute('aria-valuetext'), /ceiling/i);
  assert.match(meter.getAttribute('aria-valuetext'), /floor/i);
  lab.fire('tw-settle', 'click');
  const v1 = Number(meter.getAttribute('aria-valuenow'));
  assert.ok(v1 < v0, `settling lowers the ceiling reading (${v0} -> ${v1})`);
  assert.ok(v1 > 28, 'ceiling stays above the 28% floor line: ' + v1);
  const summary = lab.el('tw-tower').getAttribute('aria-label');
  assert.match(summary, /level 1/i); assert.match(summary, /level 2/i); assert.match(summary, /level 3/i);
});
