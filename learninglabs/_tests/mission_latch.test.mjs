import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

// Atlas/Anatomy "cleared" pills must be derived from the current F each render (#63 follow-up).
const LABS = [
  { name: 'Atlas', file: 'active_inference_atlas_educational_sim.html',
    expose: 'window.__t = { checkMission, setInter: v => { hasInteracted = v; } };',
    C: (F, post) => ({ F, policy: { pols: [{ posterior: post }], best: { posterior: post } } }) },
  { name: 'Anatomy', file: 'anatomy_of_inference_studio.html',
    expose: 'window.__t = { checkMission, setInter: () => {} };',
    C: (F, post) => ({ F, policy: { pols: [{ posterior: post }], best: { posterior: post } } }) },
];

for (const cfg of LABS) {
  test(`${cfg.name}: mission pill appears when cleared and goes away when F rises again`, () => {
    const lab = loadLab(cfg.file, { expose: cfg.expose });
    assert.deepEqual(lab.errors, []);
    lab.ctx.__t.setInter(true);
    lab.ctx.__t.checkMission(cfg.C(0.001, 0.99));
    assert.match(lab.html('mission'), /cleared/i);
    lab.ctx.__t.checkMission(cfg.C(50, 0.01));
    assert.doesNotMatch(lab.html('mission'), /cleared/i, 'stale cleared pill latched');
    assert.match(lab.html('mission'), /Target F/);
    lab.ctx.__t.checkMission(cfg.C(0.001, 0.99));
    assert.equal((lab.html('mission').match(/F target cleared|Mission cleared/g) || []).length, 1, 'duplicate pill');
  });
}
