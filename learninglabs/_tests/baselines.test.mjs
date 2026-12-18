import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { loadLab, LAB_DIR } from './harness.mjs';

// Cold-load math baselines (#39, #62, #30, #54): each sim's readouts at its presets are pinned in
// learninglabs/_baselines/<Name>.baseline.json. Regenerate deliberately with
//   UPDATE_BASELINES=1 node --test learninglabs/_tests/baselines.test.mjs
const UPDATE = !!process.env.UPDATE_BASELINES;
const dir = path.join(LAB_DIR, '_baselines');
const read = n => JSON.parse(fs.readFileSync(path.join(dir, n + '.baseline.json'), 'utf8'));
const slug = s => s.replace(/[^A-Za-z0-9]+/g, '_').replace(/^_|_$/g, '');

const SNAPSHOTS = {
  Forge() {
    const out = {};
    const names = ['Calibration Bay', 'Noisy Sensor Chamber', 'Rigid Dynamics Lock', 'Cause Prior Forge'];
    names.forEach((nm, i) => {
      const lab = loadLab('free_energy_forge_eq419.html');
      lab.set('preset', String(i)); lab.fire('loadPreset', 'click');
      out[`preset_${i}_${slug(nm)}_initial`] = { F: lab.text('Ftotal'), Fy: lab.text('Fy'), Fx: lab.text('Fx'), Fv: lab.text('Fv') };
    });
    return out;
  },
  LaplaceTower() {
    const out = {};
    for (let i = 0; i < 3; i++) {
      const lab = loadLab('laplace_tower_predictive_coding_builder.html');
      lab.set('presetSelect', String(i)); lab.fire('loadPresetBtn', 'click');
      out[`initial_preset_${i}`] = { F: lab.text('Ftot'), Fy: lab.text('Fy'), Fx: lab.text('Fx'), Fv: lab.text('Fv'), Fg: lab.text('Fg'), action_u: lab.text('uVal'), shape: lab.text('stripShape') };
    }
    return out;
  },
  POMDP() {
    const out = {};
    for (const key of ['standard', 'noisy', 'sticky']) {
      const lab = loadLab('active_inference_pomdp_machine.html');
      lab.set('presetSelect', key); lab.fire('loadPresetBtn', 'click');
      lab.fire('settleBtn', 'click');
      out[key] = { freeEnergy: lab.text('freeEnergyReadout'), policyMass: lab.text('policyMassReadout'), ticks: lab.text('tickCount') };
    }
    return out;
  },
  Atlas() {
    const out = {};
    for (let i = 0; i < 3; i++) {
      const lab = loadLab('active_inference_atlas_educational_sim.html');
      lab.set('presetSelect', String(i)); lab.fire('loadPresetBtn', 'click');
      out[`preset_${i}`] = { F: lab.text('Ftot'), Fy: lab.text('Fy'), Fx: lab.text('Fx'), Fv: lab.text('Fv'), G: lab.text('Gval') };
    }
    return out;
  },
  Anatomy() {
    const out = {};
    for (let i = 0; i < 3; i++) {
      const lab = loadLab('anatomy_of_inference_studio.html');
      lab.set('presetSelect', String(i)); lab.fire('loadPresetBtn', 'click');
      out[`preset_${i}`] = { F: lab.text('Ftot'), Fy: lab.text('Fy'), Fx: lab.text('Fx'), Fv: lab.text('Fv'), G: lab.text('Gbar'), bestPi: lab.text('bestPi') };
    }
    return out;
  },
  Frog() {
    const out = {};
    for (let i = 0; i < 3; i++) {
      const lab = loadLab('jumping_frog_generative_model_lab.html');
      lab.set('presetSelect', String(i)); lab.fire('loadPresetBtn', 'click');
      out[`preset_${i}`] = { posterior_belief: lab.text('postFrog'), exact: lab.text('stripExact') };
    }
    return out;
  },
  // #39 note: the BayesChips baseline used to be checked for existence only.
  BayesChips() {
    const out = {};
    const counts = lab => {
      const s = lab.run('getState()');
      const sel = { selectedGold: s.selectedGold, selectedSteel: s.selectedSteel, selectedTotal: s.selectedTotal };
      return { s, sel, posterior: s.selectedGold / s.selectedTotal };
    };
    const cold = loadLab('BayesChips.html');
    const d0 = counts(cold);
    out.default = { a: d0.s.a, b: d0.s.b, c: d0.s.c, d: d0.s.d, observe: cold.run('observe'), ...d0.sel, posterior: d0.posterior };
    bayesPresets().forEach(({ a, b, c, obs, label }, i) => {
      const lab = bayesPreset({ a, b, c, obs });
      const p = counts(lab);
      out[`preset_${i}_${obs === 'E' ? 'E' : 'notE'}`] = { a: p.s.a, b: p.s.b, c: p.s.c, observe: lab.run('observe'), ...p.sel, posterior: p.posterior, label };
    });
    return out;
  },
};

// The preset buttons' own data-* values and labels, read from the markup. The harness's
// document.querySelectorAll does not reach static `.presetBtn` buttons, so a preset is
// applied by replaying exactly what their click handler does, then the Update step is shown.
function bayesPresets() {
  const src = loadLab('BayesChips.html').src;
  const re = /<button[^>]*\bpresetBtn\b[^>]*\bdata-a="(\d+)" data-b="(\d+)" data-c="(\d+)" data-obs="([^"]+)"[^>]*>([^<]+)<\/button>/g;
  const presets = [...src.matchAll(re)].map(([, a, b, c, obs, label]) => ({ a, b, c, obs, label: label.trim() }));
  assert.equal(presets.length, 4, 'BayesChips preset buttons not found in the markup');
  return presets;
}

function bayesPreset({ a, b, c, obs }) {
  const lab = loadLab('BayesChips.html');
  lab.set('aSlider', a); lab.run('clampSliders()');
  lab.set('bSlider', b); lab.set('cSlider', c);
  lab.run(`setObserve(${JSON.stringify(obs)}); buildWorld(); stepTo(4)`);
  return lab;
}

for (const [name, snap] of Object.entries(SNAPSHOTS)) {
  test(`baseline ${name}`, () => {
    const now = snap();
    const file = path.join(dir, `${name}.baseline.json`);
    if (UPDATE) { fs.writeFileSync(file, JSON.stringify(now, null, 2) + '\n'); return; }
    assert.deepEqual(now, read(name), `${name} cold-load values moved; if intentional run UPDATE_BASELINES=1`);
  });
}

test('BayesChips shows the baseline posterior at the Update step of every preset', () => {
  const base = read('BayesChips');
  bayesPresets().forEach((p, i) => {
    const want = base[`preset_${i}_${p.obs === 'E' ? 'E' : 'notE'}`].posterior;
    assert.equal(bayesPreset(p).text('stripPost'), want.toFixed(3), `preset ${i}`);
  });
});

test('every sim has a baseline file (a missing baseline fails the suite)', () => {
  for (const name of Object.keys(SNAPSHOTS)) {
    assert.ok(fs.existsSync(path.join(dir, `${name}.baseline.json`)), `missing _baselines/${name}.baseline.json`);
  }
});

test('baselines record converged, finite numbers only', () => {
  const walk = v => (typeof v === 'object' ? Object.values(v).forEach(walk) : assert.ok(!/NaN|Infinity/.test(String(v)), 'bad value ' + v));
  for (const name of Object.keys(SNAPSHOTS)) walk(read(name));
});
