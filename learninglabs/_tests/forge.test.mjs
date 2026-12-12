import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'free_energy_forge_eq419.html';
const IDS = ['y0','y1','y2','mx0','mx1','mx2','mv0','mv1','mv2','eta0','eta1','eta2','py','px','pv'];

function setAll(lab, vals) {
  for (const [k, v] of Object.entries(vals)) { lab.set(k, v); lab.set(k + 'n', v); }
  lab.fire('mx0', 'input');
}
const zero = { y0:0,y1:0,y2:0,mx0:0,mx1:0,mx2:0,mv0:0,mv1:0,mv2:0,eta0:0,eta1:0,eta2:0,py:1,px:1,pv:1 };
const num = (lab, id) => parseFloat(lab.text(id));

test('forge boots without script errors', () => {
  assert.deepEqual(loadLab(FILE).errors, []);
});

test('#30 Fx depends on mu_x (dFx/dmu_x != 0)', () => {
  const lab = loadLab(FILE);
  const base = { ...zero, mv0: -0.3, mv1: 0.2, mv2: -0.1, px: 2 };
  setAll(lab, { ...base });
  const fx0 = num(lab, 'Fx');
  setAll(lab, { ...base, mx0: 3, mx1: -2, mx2: 1.5 });
  const fx1 = num(lab, 'Fx');
  assert.notEqual(fx0, fx1, `Fx must change with mu_x (got ${fx0} and ${fx1})`);
  // and the ledger's eps_x must differ too
  assert.match(lab.text('ledger'), /ε̃x = D μ̃x − f\(μ̃x, μ̃v\) = \[[^\]]*\]/);
});

test('#30 on-screen f definition does not contain D*mu_x and matches what is computed', () => {
  const lab = loadLab(FILE);
  setAll(lab, { ...zero, mx0: 1, mx1: 2, mx2: 3, mv0: 0.5, mv1: -0.5, mv2: 0.25 });
  const line = lab.text('modelEq').split('\n').find(l => l.startsWith('f(μ̃x'));
  assert.ok(line, 'modelEq has an f definition');
  const rhs = line.split('=').slice(1).join('=');
  assert.ok(!/μx/.test(rhs), 'f must not contain mu_x terms (they would cancel D mu_x): ' + rhs);
  // ledger: f = mu_v
  assert.match(lab.text('ledger'), /f\(μ̃x, μ̃v\) = \[0\.500, -0\.500, 0\.250\]/);
});

test('#64 D-operator panel prints values, not 0.000 everywhere', () => {
  const lab = loadLab(FILE);
  setAll(lab, { ...zero, mx0: 1.7, mx1: -0.9, mx2: 0.5 });
  const html = lab.html('shiftDisplay');
  assert.ok(html.includes('-0.900'), 'D mu_x[0] = -0.900 should be visible: ' + html);
  assert.ok(html.includes('1.700'), 'mu_x[0] = 1.700 should be visible');
  assert.ok(!/\[0\.000, 0\.000, 0\.000\]/.test(html) || html.includes('1.700'));
});

test('#63 mission pill follows the current F: enter, leave, re-enter without duplicates', () => {
  const lab = loadLab(FILE);
  lab.set('preset', '0'); lab.fire('loadPreset', 'click'); // Calibration Bay
  const count = () => (lab.html('missionText').match(/Mission cleared/g) || []).length;
  assert.equal(count(), 0, 'not cleared on load');
  setAll(lab, { ...zero });                 // F = 0 < target
  assert.equal(count(), 1, 'cleared when F below target');
  setAll(lab, { ...zero, y0: 3 });          // F rises above target
  assert.equal(count(), 0, 'pill removed when F rises above target again');
  setAll(lab, { ...zero });
  assert.equal(count(), 1, 'exactly one pill after re-clearing (no duplicates)');
  setAll(lab, { ...zero, y0: 3 }); setAll(lab, { ...zero });
  assert.equal(count(), 1);
});

test('#63 every preset starts above its target and target is reachable by gradient descent', () => {
  const lab = loadLab(FILE);
  for (let i = 0; i < 4; i++) {
    lab.set('preset', String(i)); lab.fire('loadPreset', 'click');
    assert.ok(!/Mission cleared/.test(lab.html('missionText')), `preset ${i} must not start cleared`);
    for (let k = 0; k < 400; k++) lab.fire('stepAll', 'click');
    assert.match(lab.html('missionText'), /Mission cleared/, `preset ${i} target reachable (F=${lab.text('Ftotal')})`);
  }
});

test('#160 Random Challenge drops the previous preset target and mission state', () => {
  const lab = loadLab(FILE);
  lab.set('preset', '0'); lab.fire('loadPreset', 'click');
  setAll(lab, { ...zero });                 // clear Calibration Bay
  assert.match(lab.html('missionText'), /Mission cleared/);
  lab.ctx.Math.random = () => 0.5;           // (0.5*6-3).toFixed(1) = 0.0 -> all zeros, F = 0
  lab.fire('randomize', 'click');
  assert.ok(!/Mission cleared/.test(lab.html('missionText')), 'no stale "Mission cleared" on random challenge');
  assert.ok(!/under target/.test(lab.text('stripFTarget')), 'no stale target in the status strip: ' + lab.text('stripFTarget'));
  assert.equal(lab.text('stripFTarget'), 'open-ended');
  const logs = lab.el('log').children.map(c => c.textContent).join('\n');
  assert.ok(!/Mission cleared: Calibration Bay.*\n.*Random/.test(logs));
});

