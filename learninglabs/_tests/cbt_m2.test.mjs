import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

const FILE = 'cbt_module_02_the_wall.html';
const open = () => { const lab = loadLab(FILE); assert.deepEqual(lab.errors, []); return lab; };
const rungs = lab => lab.el('wall-ctrl').querySelectorAll('button[data-n]');
const pick = (lab, n) => { const b = rungs(lab).find(x => x.getAttribute('data-n') === n); assert.ok(b, 'rung ' + n); b.click(); return b; };

test('#131 the wall uses `finishable`: ok/no styling, banner and note follow it', () => {
  const lab = open();
  const verdict = {};
  for (const b of rungs(lab)) {
    const n = b.getAttribute('data-n'); pick(lab, n);
    const ok = /finish-ok/.test(lab.html('wall-time')), no = /finish-no/.test(lab.html('wall-time'));
    assert.ok(ok !== no, `rung ${n}: exactly one of finish-ok / finish-no (${lab.html('wall-time')})`);
    const banner = lab.el('wall-banner').classList.contains('show');
    assert.equal(banner, no, `rung ${n}: banner shows only past the wall`);
    assert.equal(/not finishable/.test(lab.html('wall-note')), no, `rung ${n}: note says "not finishable" exactly past the wall`);
    verdict[n] = ok;
  }
  assert.equal(verdict['2'], true); assert.equal(verdict['10'], true); assert.equal(verdict['1000'], true);
  assert.equal(verdict['1e80'] ?? verdict['skyful'], false);
});

test('#131 there is an intermediate rung on each side of the wall (the boundary is discoverable)', () => {
  const lab = open();
  const ns = rungs(lab).map(b => Number(b.getAttribute('data-n') === 'skyful' ? 1e80 : b.getAttribute('data-n')));
  const status = ns.map(n => { const b = rungs(lab).find(x => Number(x.getAttribute('data-n') === 'skyful' ? 1e80 : x.getAttribute('data-n')) === n); b.click(); return [n, /finish-ok/.test(lab.html('wall-time'))]; });
  const okBig = status.filter(([n, ok]) => ok && n >= 1e9);
  const noMid = status.filter(([n, ok]) => !ok && n < 1e80);
  assert.ok(okBig.length >= 1, 'a finishable rung with >= 1e9 terms: ' + JSON.stringify(status));
  assert.ok(noMid.length >= 1, 'a not-finishable rung below 1e80 terms: ' + JSON.stringify(status));
});

test('#131 the 10^80 rung shows its finite estimate (~4.6e53 universe ages), not "infinity"', () => {
  const lab = open();
  const b = rungs(lab).find(x => /skyful|1e80/.test(x.getAttribute('data-n')));
  b.click();
  assert.ok(!/∞/.test(lab.text('wall-ops')), 'ops: ' + lab.text('wall-ops'));
  assert.ok(!/uncountable/.test(lab.text('wall-ops')));
  assert.match(lab.text('wall-terms'), /10\^80/);
  assert.match(lab.html('wall-time'), /4\.6\s*×\s*10\^53/);
});

test('#133 sailor rejects p = 1 (strictly between 0 and 1) and echoes 0.999 as 0.999', () => {
  const lab = open();
  lab.set('sail-p', '1'); lab.fire('sail-go', 'click');
  assert.match(lab.text('sail-err'), /strictly between 0 and 1/);
  assert.notEqual(lab.el('sail-err').style.display, 'none');
  assert.ok(!/nats/.test(lab.html('sail-out')), 'no surprise printed for p = 1: ' + lab.html('sail-out'));
  assert.match(lab.text('sail-err'), /certain|never be surprised|−ln\(1\)|Rule 1/);

  lab.set('sail-p', '0.999'); lab.fire('sail-go', 'click');
  const out = lab.html('sail-out');
  assert.match(out, /0\.999/);
  assert.ok(!/ 1\.00[ ,)]|\(1\.00\)/.test(out), 'must not echo 0.999 as 1.00: ' + out);
});
