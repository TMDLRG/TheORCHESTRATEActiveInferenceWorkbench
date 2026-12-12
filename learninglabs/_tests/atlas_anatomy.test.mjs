import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

// Atlas and Anatomy share the same continuous + policy math; run the same checks on both (#54, #160).
const LABS = {
  Atlas: {
    file: 'active_inference_atlas_educational_sim.html',
    expose: 'window.__t = { compute, model: () => model, policyStep, beliefStep, actionStep };',
    extreme: lab => { const m = lab.ctx.__t.model(); m.dop = 8; m.ser = 8; m.actGain = 3; m.yBase = 4; m.u = 5; lab.set('actGain', 3); lab.set('yBase', 4); },
    levelsHost: 'levelsEditor',
    // Atlas executes the best policy's control
    targetOf: C => [...C.policy.pols].sort((a, b) => b.posterior - a.posterior)[0].predictedY,
  },
  Anatomy: {
    file: 'anatomy_of_inference_studio.html',
    expose: 'window.__t = { compute, model: () => model, policyStep, beliefStep, actionStep };',
    extreme: lab => { const m = lab.ctx.__t.model(); m.u = 5; lab.set('gamma', 8); lab.set('chi', 8); lab.set('actGain', 3); lab.set('yBase', 4); },
    levelsHost: 'levelsEditor',
    // Anatomy executes the posterior-weighted (bridge) control
    targetOf: C => C.policy.pols.reduce((a, p) => a + p.posterior * p.predictedY, 0),
  },
};

for (const [name, cfg] of Object.entries(LABS)) {
  const open = (o = {}) => loadLab(cfg.file, { expose: cfg.expose, ...o });
  const T = lab => lab.ctx.__t;

  test(`${name}: boots`, () => assert.deepEqual(open().errors, []));

  test(`${name}: Fx depends on mu_x at alpha = 1`, () => {
    const lab = open();
    const m = T(lab).model();
    m.levels[0].alpha = 1;
    const fx = x => { m.levels[0].mux = [x, x / 2]; return T(lab).compute(m).Fx; };
    const v = [-5, 0, 5].map(fx).map(x => x.toFixed(6));
    assert.equal(new Set(v).size, 3, 'Fx identical across mu_x: ' + v.join(' '));
  });

  test(`${name}: policy predicted y equals the y produced by executing that policy`, () => {
    const lab = open();
    const m = T(lab).model();
    m.yBase = 0.7; m.actGain = 1.5; m.u = 0.4; // non-degenerate offsets
    const C0 = T(lab).compute(m);
    for (const p of C0.policy.pols) {
      m.u = p.control;
      const y = T(lab).compute(m).y;
      assert.ok(Math.abs(y - p.predictedY) < 1e-9, `${p.name}: predicted ${p.predictedY} vs executed y ${y}`);
    }
  });

  test(`${name}: repeated policy steps drive y to the predicted y of the best policy`, () => {
    const lab = open();
    lab.set('lrPi', 0.2);
    const m = T(lab).model();
    m.yBase = 0.7; m.actGain = 1.5; m.u = 0.4; lab.set('yBase', 0.7); lab.set('actGain', 1.5);
    const target = cfg.targetOf(T(lab).compute(m));
    for (let i = 0; i < 80; i++) T(lab).policyStep();
    const C1 = T(lab).compute(m);
    assert.ok(Math.abs(C1.y - target) < 0.05,
      `${name}: y ${C1.y} should approach predicted ${target}`);
  });

  test(`${name}: policy softmax is stable at UI extremes (no NaN)`, () => {
    const lab = open();
    cfg.extreme(lab);
    lab.fire('actGain', 'input');
    const C = T(lab).compute(T(lab).model());
    const post = C.policy.pols.map(p => p.posterior);
    assert.ok(post.every(Number.isFinite), 'posterior finite: ' + post);
    assert.ok(Math.abs(post.reduce((a, b) => a + b, 0) - 1) < 1e-9, 'posterior sums to 1');
    T(lab).policyStep();
    assert.ok(Number.isFinite(T(lab).model().u), 'u finite after policy step');
    assert.ok(Number.isFinite(C.policy.Gbar));
  });

  test(`${name}: precision / coefficient editors reject negative, empty, non-numeric`, () => {
    const lab = open();
    const inputs = lab.el(cfg.levelsHost).querySelectorAll('input[data-key]');
    assert.ok(inputs.length > 5, 'editor inputs rendered');
    const find = k => inputs.find(i => i.dataset.key === k && i.dataset.level === '0');
    for (const key of ['px', 'pv']) for (const bad of ['-100', '', 'abc']) {
      const inp = find(key); inp.value = bad; inp.dispatch('input');
      const v = T(lab).model().levels[0][key];
      assert.ok(Number.isFinite(v) && v > 0, `${key} after "${bad}" must be finite and > 0, got ${v}`);
      const C = T(lab).compute(T(lab).model());
      assert.ok(Number.isFinite(C.F) && C.Fx >= 0 && C.Fv >= 0, `F finite and terms >= 0 (F=${C.F}, Fx=${C.Fx}, Fv=${C.Fv})`);
    }
  });
}

test('Atlas: neuromodulator (precision) editors are clamped to positive finite', () => {
  const lab = loadLab(LABS.Atlas.file, { expose: LABS.Atlas.expose });
  const inputs = lab.el('levelsEditor').querySelectorAll('input[data-k]');
  const chol = inputs.find(i => i.dataset.k === 'chol');
  for (const bad of ['-100', '', 'abc']) {
    chol.value = bad; chol.dispatch('input');
    const m = lab.ctx.__t.model();
    assert.ok(Number.isFinite(m.py) && m.py > 0 && Number.isFinite(m.chol) && m.chol > 0, `py/chol after "${bad}": ${m.py}/${m.chol}`);
  }
});
