import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'active_inference_pomdp_machine.html';
const open = (preset = 'sticky') => {
  const lab = loadLab(FILE);
  lab.set('presetSelect', preset); lab.fire('loadPresetBtn', 'click');
  return lab;
};
const game = lab => lab.run('game');
const snapshot = lab => {
  const g = game(lab);
  return { F: Object.values(g.policyStats).map(s => s.F), G: Object.values(g.policyStats).map(s => s.G), pi: Object.keys(g.pi).map(k => g.pi[k]), q: JSON.parse(JSON.stringify(g.q)) };
};
const maxAbs = (a, b) => Math.max(...a.map((x, i) => Math.abs(x - b[i])));

test('boots', () => assert.deepEqual(loadLab(FILE).errors, []));

for (const preset of ['standard', 'noisy', 'sticky']) {
  test(`#62 Settle runs to a fixed point (${preset}): a second Settle changes nothing`, () => {
    const lab = open(preset);
    lab.fire('settleBtn', 'click');
    const a = snapshot(lab);
    lab.fire('settleBtn', 'click');
    const b = snapshot(lab);
    assert.ok(maxAbs(a.F, b.F) < 1e-5, `F moved by ${maxAbs(a.F, b.F)} on the second Settle`);
    assert.ok(maxAbs(a.pi, b.pi) < 1e-5, `pi moved by ${maxAbs(a.pi, b.pi)} on the second Settle`);
  });
}

test('#62 Settle has a max-iteration guard and reports its residual', () => {
  const lab = open('sticky');
  lab.fire('settleBtn', 'click');
  const g = game(lab);
  assert.ok(g.tickCount > 8 && g.tickCount <= 1000, 'ticks = ' + g.tickCount);
  assert.ok(g.settleResidual < 1e-6, 'residual ' + g.settleResidual);
  assert.match(g.log[0].text, /settled/i);
  assert.match(g.log[0].text, /converged|residual|Δ/i);
});

test('#160 beliefs carry across an action (new prior = B[a] * current belief), not reset to D', () => {
  const lab = open('sticky');
  lab.fire('settleBtn', 'click');
  const m0 = lab.run('mixStateAtTau(1)');
  const B = game(lab).model.B[1];
  const expected = [B[0][0] * m0[0] + B[0][1] * m0[1], B[1][0] * m0[0] + B[1][1] * m0[1]];
  const z = expected[0] + expected[1]; expected[0] /= z; expected[1] /= z;
  lab.run('takeAction(1, false)');
  const g = game(lab);
  const D = g.model.D;
  for (const p of [0, 1, 2, 3]) {
    assert.ok(Math.abs(g.q[p][0][0] - expected[0]) < 1e-9, `policy ${p}: q(s_1) = ${g.q[p][0]} should be the carried prior ${expected}`);
  }
  assert.ok(Math.abs(expected[0] - D[0]) > 1e-3, 'test setup: carried belief must differ from cold-start D');
});

test('#160 New episode and Reset beliefs still return to the cold-start prior D', () => {
  const lab = open('sticky');
  lab.fire('settleBtn', 'click'); lab.run('takeAction(1, false)');
  lab.fire('newEpisodeBtn', 'click');
  const g = game(lab);
  assert.deepEqual(g.q[0][0], g.model.D);
  lab.fire('settleBtn', 'click'); lab.run('takeAction(0, false)'); lab.fire('resetBeliefsBtn', 'click');
  assert.deepEqual(game(lab).q[3][0], game(lab).model.D);
});

test('#64 the "Auto-act" beat drives the real Auto-act button', () => {
  const lab = open('standard');
  const beat = lab.run('POMDP_BEATS').find(b => /auto-act/i.test(b.hero));
  const t0 = game(lab).time;
  beat.do();
  assert.equal(game(lab).time, t0 + 1, 'beat must trigger one action');
});
