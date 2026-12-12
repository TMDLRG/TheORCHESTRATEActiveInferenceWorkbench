import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

// #54: an unguarded localStorage.getItem at startup throws (SecurityError with storage disabled)
// and blanks the lab before buildWorld/loadPreset run. Every lab must boot with throwing storage.
const SIMS = [
  'BayesChips.html',
  'active_inference_atlas_educational_sim.html',
  'active_inference_pomdp_machine.html',
  'anatomy_of_inference_studio.html',
  'free_energy_forge_eq419.html',
  'jumping_frog_generative_model_lab.html',
  'laplace_tower_predictive_coding_builder.html',
];

for (const f of SIMS) {
  test(`${f} boots with throwing localStorage`, () => {
    const lab = loadLab(f, { storageThrows: true });
    assert.deepEqual(lab.errors.map(e => String(e.error)), []);
  });
}

test('safe store falls back to memory when storage throws', () => {
  const lab = loadLab('free_energy_forge_eq419.html', { storageThrows: true });
  lab.run("labStore.setItem('k','v')");
  assert.equal(lab.run("labStore.getItem('k')"), 'v');
  assert.equal(lab.run("labStore.getItem('missing')"), null);
});

test('safe store passes through to real storage when available', () => {
  const lab = loadLab('free_energy_forge_eq419.html');
  lab.run("labStore.setItem('k','v')");
  assert.equal(lab.storage.getItem('k'), 'v');
});
