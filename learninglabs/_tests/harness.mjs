// Tiny headless harness for the standalone learning labs.
// Runs a lab's inline <script> blocks in a node:vm context with a stub DOM so the
// real UI code (sliders -> update() -> readouts) can be exercised without a browser.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

export const LAB_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function noop() {}

class Listeners {
  constructor() { this.map = new Map(); }
  add(t, fn) { if (!this.map.has(t)) this.map.set(t, []); this.map.get(t).push(fn); }
  list(t) { return this.map.get(t) || []; }
}

export function loadLab(file, opts = {}) {
  const src = fs.readFileSync(path.join(LAB_DIR, file), 'utf8').replace(/\r\n/g, '\n');
  const attrsById = new Map();
  const tagRe = /<(\w+)([^>]*?\sid="([^"]+)"[^>]*)>/g;
  let m;
  while ((m = tagRe.exec(src))) {
    const attrs = {};
    for (const a of m[2].matchAll(/([\w:-]+)(?:="([^"]*)")?/g)) attrs[a[1]] = a[2] === undefined ? '' : a[2];
    attrsById.set(m[3], { tag: m[1].toLowerCase(), attrs, pos: m.index });
  }
  const els = new Map();
  const timers = [];
  const storageData = new Map();
  const storage = opts.storageThrows
    ? { getItem() { throw new Error('SecurityError'); }, setItem() { throw new Error('SecurityError'); }, removeItem() { throw new Error('SecurityError'); } }
    : { getItem: k => (storageData.has(k) ? storageData.get(k) : null), setItem: (k, v) => storageData.set(k, String(v)), removeItem: k => storageData.delete(k) };

  const ctx2d = new Proxy({}, { get: (t, k) => (k in t ? t[k] : (k === 'measureText' ? () => ({ width: 10 }) : noop)), set: (t, k, v) => { t[k] = v; return true; } });

  function makeEl(tag, attrs = {}, id = '') {
    const L = new Listeners();
    const cls = new Set((attrs.class || '').split(/\s+/).filter(Boolean));
    const el = {
      tagName: tag.toUpperCase(), id, attrs, children: [], parentNode: null, _L: L,
      value: attrs.value !== undefined ? attrs.value : '',
      checked: 'checked' in attrs, disabled: 'disabled' in attrs, hidden: 'hidden' in attrs,
      textContent: '', innerHTML: '', innerText: '', title: attrs.title || '',
      style: new Proxy({}, { get: (t, k) => (k in t ? t[k] : ''), set: (t, k, v) => { t[k] = v; return true; } }),
      dataset: {}, width: +attrs.width || 300, height: +attrs.height || 150, tabIndex: 0, offsetWidth: 100, offsetHeight: 20,
      classList: {
        add: (...c) => c.forEach(x => cls.add(x)), remove: (...c) => c.forEach(x => cls.delete(x)),
        toggle: (c, f) => { const on = f === undefined ? !cls.has(c) : !!f; on ? cls.add(c) : cls.delete(c); return on; },
        contains: c => cls.has(c),
      },
      get className() { return [...cls].join(' '); }, set className(v) { cls.clear(); String(v).split(/\s+/).filter(Boolean).forEach(x => cls.add(x)); },
      addEventListener: (t, fn) => L.add(t, fn), removeEventListener: noop,
      appendChild(c) { c.parentNode = el; el.children.push(c); return c; }, append(c) { return el.appendChild(c); }, prepend(c) { return el.appendChild(c); },
      removeChild(c) { el.children = el.children.filter(x => x !== c); return c; }, insertBefore(c) { return el.appendChild(c); },
      remove: noop, setAttribute(k, v) { el.attrs[k] = String(v); }, getAttribute: k => (k in el.attrs ? el.attrs[k] : null),
      hasAttribute: k => k in el.attrs, removeAttribute(k) { delete el.attrs[k]; },
      focus() { doc.activeElement = el; }, blur() { if (doc.activeElement === el) doc.activeElement = doc.body; }, select: noop, scrollIntoView: noop,
      click() { el.dispatch('click'); },
      dispatch(type, extra = {}) { const ev = { type, target: el, currentTarget: el, key: '', preventDefault() { ev.defaultPrevented = true; }, stopPropagation: noop, ...extra }; L.list(type).forEach(fn => fn.call(el, ev)); return ev; },
      dispatchEvent(ev) { L.list(ev.type).forEach(fn => fn.call(el, ev)); return true; },
      querySelector: sel => sel.startsWith('#') ? doc.getElementById(sel.slice(1)) : stubFor('q:' + sel),
      querySelectorAll: () => [], closest: () => null, matches: () => false, contains: () => false,
      getBoundingClientRect: () => ({ left: 0, top: 0, width: 100, height: 20, right: 100, bottom: 20 }),
      getContext: () => ctx2d, toDataURL: () => '', insertAdjacentHTML: noop, replaceChildren: noop, cloneNode: () => makeEl(tag, { ...attrs }, ''),
      options: [], selectedIndex: 0, offsetParent: {},
    };
    return el;
  }
  const generic = new Map();
  function stubFor(key) { if (!generic.has(key)) generic.set(key, makeEl('div', {}, key)); return generic.get(key); }

  const docL = new Listeners();
  const doc = {
    activeElement: null,
    getElementById(id) {
      if (els.has(id)) return els.get(id);
      const info = attrsById.get(id);
      if (!info) return null;
      const el = makeEl(info.tag, info.attrs, id);
      if (info.tag === 'select') {
        const re = /<option[^>]*?value="([^"]*)"([^>]*)>/g; re.lastIndex = info.pos; const sel = src.indexOf('</select>', info.pos);
        const vals = []; let o; let selected;
        while ((o = re.exec(src)) && o.index < sel) { vals.push(o[1]); if (/selected/.test(o[2])) selected = o[1]; }
        el.value = selected !== undefined ? selected : (vals[0] || '');
      }
      els.set(id, el); return el;
    },
    createElement: t => makeEl(t), createElementNS: (n, t) => makeEl(t), createTextNode: t => ({ textContent: t }),
    querySelector: sel => sel.startsWith('#') ? doc.getElementById(sel.slice(1)) : stubFor('q:' + sel),
    querySelectorAll: () => [], addEventListener: (t, fn) => docL.add(t, fn), removeEventListener: noop,
    documentElement: null, body: null, head: null, title: '', readyState: 'complete', fonts: { ready: Promise.resolve() },
    _L: docL,
  };
  doc.body = makeEl('body'); doc.head = makeEl('head'); doc.documentElement = makeEl('html'); doc.activeElement = doc.body;

  const winL = new Listeners();
  const sandbox = {
    document: doc, localStorage: storage, sessionStorage: storage, console,
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; }, clearTimeout: noop,
    setInterval: () => 0, clearInterval: noop, requestAnimationFrame: () => 0, cancelAnimationFrame: noop,
    addEventListener: (t, fn) => winL.add(t, fn), removeEventListener: noop,
    matchMedia: () => ({ matches: false, addEventListener: noop, addListener: noop }),
    getComputedStyle: () => ({ getPropertyValue: () => '' }), innerWidth: 1280, innerHeight: 800, scrollX: 0, scrollY: 0,
    location: { hash: '', search: '', href: 'file:///lab.html' }, navigator: { userAgent: 'node', clipboard: {} }, performance: { now: () => 0 },
    alert: noop, confirm: () => true, prompt: () => null, Image: function () {}, devicePixelRatio: 1, open: noop,
    URL, Blob: function () {}, history: { replaceState: noop, pushState: noop }, ResizeObserver: function () { this.observe = noop; this.disconnect = noop; },
    IntersectionObserver: function () { this.observe = noop; this.disconnect = noop; }, MutationObserver: function () { this.observe = noop; this.disconnect = noop; },
    CustomEvent: function (t, o) { this.type = t; Object.assign(this, o || {}); }, Event: function (t, o) { this.type = t; Object.assign(this, o || {}); },
    HTMLElement: function () {}, Math: Object.create(Math), Date, JSON, Number, String, Array, Object, Promise, Map, Set,
  };
  // deterministic randomness unless a test overrides it
  let seed = opts.seed ?? 12345;
  sandbox.Math.random = () => { seed = (seed * 1664525 + 1013904223) % 4294967296; return seed / 4294967296; };
  sandbox.window = sandbox; sandbox.self = sandbox; sandbox.globalThis = sandbox; sandbox.top = sandbox; sandbox.parent = sandbox;
  const ctx = vm.createContext(sandbox);

  const scripts = [...src.matchAll(/<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g)].map(s => s[1]);
  const errors = [];
  scripts.forEach((code, i) => {
    try { vm.runInContext(code, ctx, { filename: `${file}#script${i}` }); }
    catch (e) { errors.push({ script: i, error: e }); }
  });

  const lab = {
    ctx, doc, errors, timers, storage, src,
    el: id => doc.getElementById(id),
    run: code => vm.runInContext(code, ctx),
    set(id, v) { const e = doc.getElementById(id); e.value = String(v); return e; },
    fire(id, type = 'click', extra) { return doc.getElementById(id).dispatch(type, extra); },
    text: id => doc.getElementById(id).textContent,
    html: id => doc.getElementById(id).innerHTML,
    flushTimers() { while (timers.length) timers.shift().fn(); },
  };
  return lab;
}
