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
      textContent: '', innerText: '', title: attrs.title || '', _html: '', _nodes: null,
      get innerHTML() { return el._html; }, set innerHTML(v) { el._html = String(v); el._nodes = null; },
      style: new Proxy({}, { get: (t, k) => (k in t ? t[k] : ''), set: (t, k, v) => { t[k] = v; return true; } }),
      dataset: {}, width: +attrs.width || 300, height: +attrs.height || 150, tabIndex: 0, offsetWidth: 100, offsetHeight: 20,
      _mo: [],
      classList: {
        add: (...c) => { c.forEach(x => cls.add(x)); notify(el); }, remove: (...c) => { c.forEach(x => cls.delete(x)); notify(el); },
        toggle: (c, f) => { const on = f === undefined ? !cls.has(c) : !!f; on ? cls.add(c) : cls.delete(c); notify(el); return on; },
        contains: c => cls.has(c),
      },
      get className() { return [...cls].join(' '); }, set className(v) { cls.clear(); String(v).split(/\s+/).filter(Boolean).forEach(x => cls.add(x)); notify(el); },
      addEventListener: (t, fn) => L.add(t, fn), removeEventListener: noop,
      appendChild(c) { c.parentNode = el; el.children.push(c); return c; }, append(c) { return el.appendChild(c); }, prepend(c) { c.parentNode = el; el.children.unshift(c); return c; },
      removeChild(c) { el.children = el.children.filter(x => x !== c); return c; }, insertBefore(c) { return el.appendChild(c); },
      remove: noop, setAttribute(k, v) { el.attrs[k] = String(v); notify(el); }, getAttribute: k => (k in el.attrs ? el.attrs[k] : null),
      hasAttribute: k => k in el.attrs, removeAttribute(k) { delete el.attrs[k]; },
      focus() { doc.activeElement = el; }, blur() { if (doc.activeElement === el) doc.activeElement = doc.body; }, select: noop, scrollIntoView: noop,
      click() { el.dispatch('click'); },
      dispatch(type, extra = {}) {
        const ev = { type, target: el, currentTarget: el, key: '', preventDefault() { ev.defaultPrevented = true; }, stopPropagation: noop, ...extra };
        L.list(type).forEach(fn => fn.call(el, ev));
        if (typeof el['on' + type] === 'function') el['on' + type].call(el, ev);
        if (type === 'keydown' || type === 'click') docL.list(type).forEach(fn => fn.call(doc, ev));
        return ev;
      },
      dispatchEvent(ev) { L.list(ev.type).forEach(fn => fn.call(el, ev)); return true; },
      querySelector: sel => sel.startsWith('#') ? doc.getElementById(sel.slice(1)) : stubFor('q:' + sel),
      querySelectorAll: sel => queryParsed(el, sel), closest: () => null, matches: () => false, contains: () => false,
      getBoundingClientRect: () => ({ left: 0, top: 0, width: 100, height: 20, right: 100, bottom: 20 }),
      getContext: () => ctx2d, toDataURL: () => '', insertAdjacentHTML(pos, h) { el.innerHTML = pos === 'afterbegin' ? h + el._html : el._html + h; }, replaceChildren: noop, cloneNode: () => makeEl(tag, { ...attrs }, ''),
      options: [], selectedIndex: 0, offsetParent: {},
    };
    return el;
  }
  // Very small selector support over the HTML a lab assigns to innerHTML (tag, .class, [attr], tag[attr="v"]).
  function camel(k) { return k.replace(/^data-/, '').replace(/-([a-z])/g, (_, c) => c.toUpperCase()); }
  function parsedNodes(host) {
    if (host._nodes) return host._nodes;
    const out = [];
    const tagRe2 = /<(\w+)((?:\s+[\w:-]+(?:="[^"]*")?)*)\s*\/?>/g;
    let t;
    while ((t = tagRe2.exec(host._html))) {
      const attrs = {};
      for (const a of t[2].matchAll(/([\w:-]+)(?:="([^"]*)")?/g)) attrs[a[1]] = a[2] === undefined ? '' : a[2];
      const shared = attrs.id ? doc.getElementById(attrs.id) : null;
      const kid = shared || makeEl(t[1], attrs, attrs.id || '');
      for (const k of Object.keys(attrs)) if (k.startsWith('data-')) kid.dataset[camel(k)] = attrs[k];
      kid.parentNode = host;
      out.push(kid);
    }
    host._nodes = out;
    return out;
  }
  function selMatch(sel, kid) {
    const attrs = kid.attrs, classes = (attrs.class || '').split(/\s+/);
    return sel.split(',').map(p => p.trim()).some(p => {
      const m2 = /^(\w+)?((?:\.[\w-]+)*)(?:\[([\w-]+)(?:="([^"]*)")?\])?$/.exec(p);
      if (!m2) return false;
      if (m2[1] && m2[1].toLowerCase() !== kid.tagName.toLowerCase()) return false;
      if (m2[2] && !m2[2].split('.').filter(Boolean).every(c => classes.includes(c))) return false;
      if (m2[3] && !(m2[3] in attrs)) return false;
      if (m2[4] !== undefined && attrs[m2[3]] !== m2[4]) return false;
      return true;
    });
  }
  function queryParsed(host, sel) {
    const kids = parsedNodes(host);
    const seen = new Set();
    const res = [];
    for (const k of [...kids, ...host.children]) {
      if (selMatch(sel, k) && !seen.has(k)) { seen.add(k); res.push(k); }
      for (const d of queryParsed(k, sel)) if (!seen.has(d)) { seen.add(d); res.push(d); }
    }
    return res;
  }
  // original markup between an element's open and matching close tag (so querySelectorAll sees static children)
  function staticInner(info) {
    if (/^(input|img|br|hr|meta|link|canvas)$/.test(info.tag)) return '';
    const openEnd = src.indexOf('>', info.pos) + 1;
    const re = new RegExp('<(/?)' + info.tag + '\\b[^>]*?(/?)>', 'g'); re.lastIndex = openEnd;
    let depth = 1, m2;
    while ((m2 = re.exec(src))) { if (m2[1]) depth--; else if (!m2[2]) depth++; if (depth === 0) return src.slice(openEnd, m2.index); }
    return '';
  }
  function notify(el) { el._mo.forEach(fn => fn()); }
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
      el._html = staticInner(info);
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
    IntersectionObserver: function () { this.observe = noop; this.disconnect = noop; },
    // synchronous stand-in: calls back whenever classList / setAttribute change on an observed element
    MutationObserver: function (cb) { this.observe = el => { el._mo.push(() => cb([{ type: 'attributes', target: el }], this)); }; this.disconnect = noop; },
    CustomEvent: function (t, o) { this.type = t; Object.assign(this, o || {}); }, Event: function (t, o) { this.type = t; Object.assign(this, o || {}); },
    HTMLElement: function () {}, Math: Object.create(Math), Date, JSON, Number, String, Array, Object, Promise, Map, Set,
  };
  // deterministic randomness unless a test overrides it
  let seed = opts.seed ?? 12345;
  sandbox.Math.random = () => { seed = (seed * 1664525 + 1013904223) % 4294967296; return seed / 4294967296; };
  sandbox.window = sandbox; sandbox.self = sandbox; sandbox.globalThis = sandbox; sandbox.top = sandbox; sandbox.parent = sandbox;
  const ctx = vm.createContext(sandbox);

  const scripts = [...src.matchAll(/<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g)].map(s => s[1]);
  // opts.expose = code run INSIDE the simulation script's closure (just before its final "})();") so tests can
  // reach private math: e.g. expose: 'window.__t = { compute, model: () => model };'
  if (opts.expose) {
    // the simulation script = the longest inline script that is not the shared Learning Shell
    let ix = -1;
    scripts.forEach((s, i) => { if (!/Learning Shell/.test(s) && (ix < 0 || s.length > scripts[ix].length)) ix = i; });
    const at = scripts[ix].lastIndexOf('})()');
    if (at < 0) throw new Error('expose: no IIFE close found');
    scripts[ix] = scripts[ix].slice(0, at) + ';' + opts.expose + '\n' + scripts[ix].slice(at);
  }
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
