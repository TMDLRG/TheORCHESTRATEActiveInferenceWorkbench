import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'laplace_tower_predictive_coding_builder.html';
const EXPOSE = 'window.__t = { compute, model: () => model, uGradient, beliefStep, actionStep };';
const open = (o = {}) => loadLab(FILE, { expose: EXPOSE, ...o });
const T = lab => lab.ctx.__t;
const loadPreset = (lab, i) => { lab.set('presetSelect', String(i)); lab.fire('loadPresetBtn', 'click'); };

test('boots; survives throwing localStorage (#54)', () => {
  const lab = open({ storageThrows: true });
  assert.deepEqual(lab.errors.map(e => String(e.error)), []);
  assert.match(lab.text('Ftot'), /^\d/);
});

test('#54 Fx depends on mu_x even at alpha = 1 (eps_x is not self-referential)', () => {
  const lab = open();
  const m = T(lab).model();
  m.levels[0].alpha = 1;
  const fx = x => { m.levels[0].mux = [x, x / 2]; return T(lab).compute(m).Fx; };
  const [a, b, c] = [fx(-5), fx(0), fx(5)];
  assert.ok(new Set([a.toFixed(6), b.toFixed(6), c.toFixed(6)]).size === 3, `Fx identical across mu_x: ${a} ${b} ${c}`);
  // finite-difference: dFx/dmu_x != 0 away from the optimum
  m.levels[0].mux = [2, 1]; const f0 = T(lab).compute(m).Fx;
  m.levels[0].mux = [2.001, 1]; const f1 = T(lab).compute(m).Fx;
  assert.ok(Math.abs(f1 - f0) > 1e-6);
});

test('#54 the sensory target slider changes F and the action gradient', () => {
  const lab = open();
  const out = [];
  for (const y of [-4, 0, 4]) {
    lab.set('yTarget', y); lab.set('yTargetN', y); lab.fire('yTarget', 'input');
    out.push([lab.text('Ftot'), T(lab).uGradient(T(lab).model()).toFixed(6)].join('/'));
  }
  assert.equal(new Set(out).size, 3, 'yTarget -4/0/4 must give distinct F and uGrad: ' + out.join(' | '));
});

test('#54 on-screen equations mention the sensory-target term and the new f', () => {
  const lab = open();
  assert.match(lab.text('summaryEq'), /y\*|sensory target/i);
  assert.ok(!/not directly used in F/.test(lab.text('ledger')));
  assert.match(lab.text('summaryEq'), /α·μx\^\(i\)\[k\] \+ β·μv\^\(i\)\[k\]/);
});

test('#63 missions start uncleared, are reachable, and the pill follows the current F', () => {
  for (let i = 0; i < 3; i++) {
    const lab = open();
    loadPreset(lab, i); lab.set('lrMu', 0.2); lab.set('lrU', 0.2);
    assert.ok(!/Mission cleared/.test(lab.html('mission')), `preset ${i} must not start cleared (F=${lab.text('Ftot')})`);
    for (let k = 0; k < 150 && !/Mission cleared/.test(lab.html('mission')); k++) { T(lab).beliefStep(); T(lab).actionStep(); }
    assert.match(lab.html('mission'), /Mission cleared/, `preset ${i} target reachable (F=${lab.text('Ftot')})`);
    assert.equal((lab.html('mission').match(/Mission cleared/g) || []).length, 1);
    // push F back above target: pill must go away
    T(lab).model().u = 5; lab.fire('yBase', 'input');
    assert.ok(!/Mission cleared/.test(lab.html('mission')), `preset ${i}: pill must clear when F rises (F=${lab.text('Ftot')})`);
  }
});

test('#160 precision / coefficient editors reject negative, empty and non-numeric values', () => {
  const lab = open();
  const inputs = lab.el('levelsEditor').querySelectorAll('input[data-hook]');
  assert.ok(inputs.length > 5);
  const byHook = h => inputs.find(i => i.dataset.hook === h);
  for (const [hook, bad] of [['px|0', '-100'], ['pv|0', '-100'], ['px|0', ''], ['pv|0', 'abc']]) {
    const inp = byHook(hook); inp.value = bad; inp.dispatch('input');
    const L = T(lab).model().levels[0];
    const key = hook.split('|')[0];
    assert.ok(Number.isFinite(L[key]) && L[key] > 0, `${key} after "${bad}" must stay finite and > 0, got ${L[key]}`);
    const C = T(lab).compute(T(lab).model());
    assert.ok(Number.isFinite(C.F) && C.Fx >= 0 && C.Fv >= 0, `F terms stay finite non-negative after ${hook}="${bad}"`);
    assert.ok(!/NaN/.test(lab.text('Ftot')));
  }
});
