import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'jumping_frog_generative_model_lab.html';
const EXPOSE = 'window.__t = { compute, model: () => model, expectedInfoGain };';
const open = (preset = 0) => {
  const lab = loadLab(FILE, { expose: EXPOSE });
  lab.set('presetSelect', String(preset)); lab.fire('loadPresetBtn', 'click');
  lab.set('lrBelief', 0.6);
  return lab;
};
const cleared = lab => (lab.html('mission').match(/Mission cleared/g) || []).length;
const steps = (lab, n = 40) => { for (let i = 0; i < n; i++) lab.fire('beliefStepBtn', 'click'); };
const setObs = (lab, id, v) => { lab.set(id, v); lab.fire(id, 'input'); };

test('boots', () => assert.deepEqual(loadLab(FILE).errors, []));

test('#63 no preset starts cleared; each mission is achievable by its stated action', () => {
  for (const i of [0, 1, 2]) assert.equal(cleared(open(i)), 0, `preset ${i} must not start cleared`);

  let lab = open(0); steps(lab);
  assert.equal(cleared(lab), 1, 'clear jumping frog: belief steps lift posterior above 0.90');

  lab = open(1);                                   // ambiguous animal: negative-result demonstration
  setObs(lab, 'actionChoice', 'touch'); steps(lab);
  assert.equal(cleared(lab), 1, 'ambiguous animal: touching an unclear surface leaves the posterior low');
  assert.ok(!/0\.90/.test(lab.html('mission')), 'ambiguous preset must not advertise the unreachable > 0.90 target: ' + lab.html('mission'));

  lab = open(2);                                   // conflicting cues: let the tactile channel win
  setObs(lab, 'obsTactile', 'wrinkly'); setObs(lab, 'actionChoice', 'touch'); steps(lab);
  assert.equal(cleared(lab), 1, 'conflicting cues: tactile wrinkly + touch passes the target');
});

test('#63 mission pill follows the current posterior (leaves again, never duplicates)', () => {
  const lab = open(0); steps(lab);
  assert.equal(cleared(lab), 1);
  setObs(lab, 'obsVisual', 'still_green'); setObs(lab, 'obsAudio', 'quiet'); setObs(lab, 'obsIntero', 'calm'); setObs(lab, 'obsTactile', 'smooth');
  steps(lab);
  assert.equal(cleared(lab), 0, 'pill removed once the posterior drops below target again; posterior=' + lab.ctx.__t.model().posterior);
  setObs(lab, 'obsVisual', 'jumping_green'); setObs(lab, 'obsAudio', 'croak'); setObs(lab, 'obsIntero', 'high_hr'); setObs(lab, 'obsTactile', 'wrinkly');
  steps(lab, 60);
  assert.equal(cleared(lab), 1, 'exactly one pill after re-clearing');
});

test('#160 Action step is a deterministic argmax of expected info gain (Selected == Target)', () => {
  for (const preset of [0, 1, 2]) for (const lr of [0.05, 0.35, 1]) { // lr is no longer a control: the argmax is always adopted
    const lab = open(preset);
    lab.ctx.Math.random = () => 0.99; // an old probabilistic adoption (random < lr) would never fire
    lab.fire('actionStepBtn', 'click');
    const entry = lab.el('log').children[0].textContent;
    const m = entry.match(/Target=(\w+)\. Selected=(\w+)/);
    assert.ok(m, 'log line: ' + entry);
    assert.equal(m[1], m[2], `lr=${lr} preset=${preset}: ${entry}`);
    assert.equal(lab.el('actionChoice').value, m[1]);
  }
});

test('#160 likelihood editor clamps to a valid probability range (no >1, negative, or NaN)', () => {
  const lab = open(0);
  const inputs = lab.el('likelihoodEditor').querySelectorAll('input[data-mod]');
  assert.ok(inputs.length >= 12);
  const vis = inputs.find(i => i.dataset.mod === 'visual' && i.dataset.key === 'jumping_green');
  for (const bad of ['2', '-1', '', 'abc', '1e9']) {
    vis.value = bad; vis.dispatch('input');
    const p = lab.ctx.__t.model().lik.visual.jumping_green;
    assert.ok(Number.isFinite(p) && p >= 0.01 && p <= 0.98, `likelihood after "${bad}" = ${p}`);
    const c = lab.ctx.__t.compute();
    assert.ok(Number.isFinite(c.exact) && c.exact >= 0 && c.exact <= 1, `posterior after "${bad}" = ${c.exact}`);
  }
});

test('#63 the status strip shows the current preset target, not a hard-coded > 0.90', () => {
  const lab = open(1);
  assert.ok(!/0\.90/.test(lab.text('stripPostTarget')), lab.text('stripPostTarget'));
  assert.match(lab.text('stripPostTarget'), /< 0\.05/);
  setObs(lab, 'actionChoice', 'touch'); steps(lab);
  assert.match(lab.text('stripPostTarget'), /cleared/);
  const lab2 = open(0);
  assert.match(lab2.text('stripPostTarget'), /> 0\.90/);
});
