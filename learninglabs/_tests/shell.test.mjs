import test from 'node:test';
import assert from 'node:assert/strict';
import { loadLab } from './harness.mjs';

// #64: the shared Learning Shell declares its side panel / picker aria-modal but never moved focus into
// them or kept Tab inside, so keyboard and screen-reader users could wander into the background.
const SIMS = [
  'BayesChips.html',
  'active_inference_atlas_educational_sim.html',
  'active_inference_pomdp_machine.html',
  'anatomy_of_inference_studio.html',
  'free_energy_forge_eq419.html',
  'jumping_frog_generative_model_lab.html',
  'laplace_tower_predictive_coding_builder.html',
];
const SEL = 'a[href],button,input,select,textarea,[tabindex]';
const focusables = el => el.querySelectorAll(SEL).filter(e => !e.disabled && e.getAttribute('tabindex') !== '-1');

for (const f of SIMS) {
  test(`${f}: opening the glossary panel moves focus inside and traps Tab / Shift+Tab`, () => {
    const lab = loadLab(f);
    lab.fire('lsPickerDismiss', 'click'); // first-visit audience picker is itself a modal; dismiss it
    const panel = lab.el('lsPanel');
    const dock = lab.el('lsDockGlossary');
    dock.focus();
    lab.fire('lsDockGlossary', 'click');
    assert.ok(panel.classList.contains('on'), 'panel opened');
    const inside = focusables(panel);
    assert.ok(inside.length >= 1, 'panel has focusable controls');
    assert.ok(inside.includes(lab.doc.activeElement) || lab.doc.activeElement === panel,
      'initial focus must be inside the dialog, was ' + (lab.doc.activeElement && lab.doc.activeElement.id || lab.doc.activeElement.tagName));
    // Tab from the last control wraps to the first
    inside[inside.length - 1].focus();
    let ev = lab.doc.activeElement.dispatch('keydown', { key: 'Tab', shiftKey: false });
    assert.ok(lab.doc.activeElement === inside[0], 'Tab from last wraps to first');
    assert.ok(ev.defaultPrevented);
    // Shift+Tab from the first wraps to the last
    inside[0].focus();
    ev = lab.doc.activeElement.dispatch('keydown', { key: 'Tab', shiftKey: true });
    assert.ok(lab.doc.activeElement === inside[inside.length - 1], 'Shift+Tab from first wraps to last');
    // Escape closes and focus returns to the opener
    lab.doc.activeElement.dispatch('keydown', { key: 'Escape' });
    assert.ok(!panel.classList.contains('on'), 'Escape closes');
    assert.ok(lab.doc.activeElement === dock, 'focus returns to the control that opened the panel');
  });
}

for (const f of SIMS) {
  test(`${f}: the first-visit audience picker (aria-modal) takes initial focus and traps Tab`, () => {
    const lab = loadLab(f);
    const picker = lab.el('lsPickerOverlay');
    assert.ok(picker.classList.contains('on'), 'picker is open on first visit');
    const inside = focusables(picker);
    assert.ok(inside.includes(lab.doc.activeElement), 'initial focus inside picker');
    inside[inside.length - 1].focus();
    lab.doc.activeElement.dispatch('keydown', { key: 'Tab', shiftKey: false });
    assert.ok(lab.doc.activeElement === inside[0], 'Tab wraps inside the picker');
  });
}
