// The Narrator hook in app.js, run for real (with narration.js) against a small fake
// DOM, fetch, <audio> and speechSynthesis.
// Run: node --test test/js/narrator_hook.test.mjs (narration_js_test.exs runs it in mix test).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const asset = (name) => readFileSync(new URL(`../../priv/static/assets/${name}`, import.meta.url), "utf8");
const chapterText = (name) =>
  readFileSync(new URL(`../../priv/static/book/chapters/${name}.txt`, import.meta.url), "utf8");

const turn = () => new Promise((resolve) => setImmediate(resolve));
async function until(pred, tries = 20000) {
  for (let i = 0; i < tries; i++) {
    if (pred()) return;
    await turn();
  }
  throw new Error("the condition never held");
}

class El {
  constructor(tag) {
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.style = {};
    this.dataset = {};
    this.attrs = {};
    this.listeners = {};
    this.text = "";
    this.value = "";
    this.selected = false;
  }
  appendChild(child) {
    this.children.push(child);
    return child;
  }
  insertAdjacentElement(_where, el) {
    this.next = el;
    return el;
  }
  setAttribute(k, v) {
    this.attrs[k] = String(v);
  }
  getAttribute(k) {
    return this.attrs[k] ?? null;
  }
  addEventListener(type, fn) {
    (this.listeners[type] ??= []).push(fn);
  }
  click() {
    for (const fn of this.listeners.click || []) fn({});
  }
  get textContent() {
    return this.text + this.children.map((c) => c.textContent).join("");
  }
  set textContent(v) {
    this.text = String(v);
    this.children = [];
  }
  get innerText() {
    return this.textContent;
  }
  set innerText(v) {
    this.textContent = v;
  }
  find(cls) {
    if (this.className === cls) return this;
    for (const c of this.children) {
      const hit = c.find(cls);
      if (hit) return hit;
    }
    return null;
  }
}

class Select extends El {
  get value() {
    const opts = this.children;
    return (opts.find((o) => o.selected) || opts[0] || { value: "" }).value;
  }
  set value(_v) {}
}

// One page with one Narrator button.  `voices`: "pending" | "down" | a list.
function page({ voices = "pending", dataset = {}, chapter = null } = {}) {
  const calls = [];
  const byId = {};
  const audios = [];
  const spoken = [];
  const listeners = {};
  let hooks;
  let jobs = 0;

  const btn = new El("button");
  btn.text = "🔊 Narrate this session";
  Object.assign(btn.dataset, dataset);
  btn.attrs["phx-hook"] = "Narrator";
  const host = new El("div");
  byId["narrate-controls"] = host;
  const sessionText = new El("p");
  sessionText.text = "The agent predicts what it will see. It acts to make that come true.";

  const json = (body, status = 200) => new Response(JSON.stringify(body), { status });
  const fetch = async (url, init) => {
    calls.push({ url, body: init && init.body ? JSON.parse(init.body) : null });
    if (url === "/speech/voices") {
      if (voices === "pending") return new Promise(() => {});
      if (voices === "down") return json({ error: "speech upstream unreachable" }, 503);
      return json(voices);
    }
    if (url === "/speech/submit") return json({ job_id: `job-${jobs++}`, status: "queued" });
    if (url.startsWith("/speech/audio/")) {
      return new Response("RIFF" + url.slice("/speech/audio/".length), { status: 200, headers: { "x-duration-ms": "900" } });
    }
    if (url.startsWith("/speech/stop/")) return json({ stopped: [] });
    if (url.startsWith("/book/chapters/")) return chapter === null ? new Response("", { status: 404 }) : new Response(chapter);
    throw new Error(`unexpected fetch ${url}`);
  };

  class Audio {
    constructor(url) {
      this.url = url;
      this.listeners = {};
      this.paused = true;
      audios.push(this);
    }
    addEventListener(t, fn) {
      (this.listeners[t] ??= []).push(fn);
    }
    emit(t) {
      (this.listeners[t] || []).forEach((fn) => fn({}));
    }
    play() {
      this.paused = false;
      this.emit("play");
      if (flags.autoEnd) setImmediate(() => this.end());
      return Promise.resolve();
    }
    pause() {
      this.paused = true;
      this.emit("pause");
    }
    end() {
      if (this.paused) return;
      this.paused = true;
      this.emit("ended");
    }
  }
  const flags = { autoEnd: true };

  const speechSynthesis = {
    cancelled: 0,
    speak(u) {
      spoken.push(u.text);
      setImmediate(() => u.onend && u.onend());
    },
    cancel() {
      this.cancelled++;
    },
    pause() {},
    resume() {},
  };
  class SpeechSynthesisUtterance {
    constructor(text) {
      this.text = text;
    }
  }

  const document = {
    readyState: "loading",
    addEventListener() {},
    createElement: (tag) => (tag === "select" ? new Select(tag) : new El(tag)),
    getElementById: (id) => byId[id] || null,
    querySelector(sel) {
      if (sel === "meta[name='csrf-token']") return { getAttribute: () => "csrf" };
      if (sel === "#session-narration") return sessionText;
      if (sel === `[phx-hook="Narrator"][data-chapter="${btn.dataset.chapter}"]`) return btn;
      return null;
    },
  };
  const window = {
    addEventListener: (type, fn) => (listeners[type] ??= []).push(fn),
    Phoenix: { Socket: class {} },
    LiveView: {
      LiveSocket: class {
        constructor(_path, _socket, opts) {
          hooks = opts.hooks;
        }
        connect() {}
      },
    },
    fetch,
    speechSynthesis,
    SpeechSynthesisUtterance,
  };
  let blobs = 0;
  const context = vm.createContext({
    window,
    document,
    fetch,
    Audio,
    AbortController,
    URL: { createObjectURL: () => `blob:${blobs++}`, revokeObjectURL() {} },
    requestAnimationFrame: () => 1,
    cancelAnimationFrame() {},
    // The voice-list timeout must not keep the test process alive.
    setTimeout: (fn, ms) => {
      const t = setTimeout(fn, ms);
      t.unref();
      return t;
    },
    clearTimeout,
    console,
  });
  vm.runInContext(asset("narration.js"), context);
  vm.runInContext(asset("app.js"), context);

  const hook = { el: btn };
  const mounted = hooks.Narrator.mounted.call(hook);
  const controls = () => host.children[0] || btn.next;
  return {
    page: flags,
    btn,
    hook,
    hooks,
    mounted,
    calls,
    audios,
    spoken,
    speechSynthesis,
    listeners,
    controls,
    note: () => controls().find("narrator-note").textContent,
    coverage: () => controls().find("narrator-coverage").textContent,
    segment: () => controls().find("narrator-segment").textContent,
    submitted: () => calls.filter((c) => c.url === "/speech/submit").map((c) => c.body),
  };
}

test("the button works at once while the voice list is still loading (it used to ignore clicks)", async () => {
  const p = page({ voices: "pending", dataset: { target: "#session-narration", controls: "narrate-controls" } });
  assert.equal(p.mounted, undefined, "mounted() must not wait for anything");
  assert.ok(p.btn.listeners.click && p.btn.listeners.click.length === 1, "no click handler yet");
  p.btn.click();
  assert.equal(p.btn.innerText, "⏹ Stop narration");
  await until(() => p.submitted().length === 1);
  assert.deepEqual(p.submitted()[0], {
    text: "The agent predicts what it will see. It acts to make that come true.",
    voice: "piper_jenny",
  });
  await until(() => p.note().startsWith("Finished"));
  assert.equal(p.segment(), "Segment 1 of 1");
  assert.match(p.coverage(), /whole text, start to end: 68 characters in 1 segment/);
});

test("with the voice service down, the button reads with the browser's voice and says so", async () => {
  const p = page({ voices: "down", dataset: { target: "#session-narration", controls: "narrate-controls" } });
  await until(() => p.calls.length === 1);
  await until(() => p.controls().children[3].children[0].textContent.startsWith("Browser voice"));
  p.page.autoEnd = true;
  p.btn.click();
  await until(() => p.note().startsWith("Finished") || p.note().includes("not available"));
  await until(() => p.note().startsWith("Finished"));
  assert.equal(p.submitted().length, 0, "nothing is sent to a service that is down");
  assert.equal(p.spoken.join(""), "The agent predicts what it will see. It acts to make that come true.");
});

test("the browser-voice note is shown while it reads", async () => {
  const p = page({ voices: "down", dataset: { target: "#session-narration", controls: "narrate-controls" } });
  await until(() => p.controls().children[3].children[0].textContent.startsWith("Browser voice"));
  p.speechSynthesis.speak = (u) => p.spoken.push(u.text); // keep the first utterance going
  p.btn.click();
  await until(() => p.spoken.length === 1);
  assert.match(p.note(), /voice service is not available: your browser's voice reads instead/);
  p.btn.click(); // Stop
  assert.equal(p.speechSynthesis.cancelled, 1);
  assert.equal(p.controls().style.display, "none");
});

test("a chapter button reads the whole chapter: every segment, in order, start to end", async () => {
  const text = chapterText("ch01");
  const p = page({
    voices: [{ short_name: "piper_jenny", name: "Jenny" }, { short_name: "piper_amy", name: "Amy" }],
    dataset: { chapter: "1", controls: "narrate-controls" },
    chapter: text,
  });
  await until(() => p.controls().children[3].children.length === 2);
  p.btn.click();
  await until(() => p.note().startsWith("Finished"));
  const chapterFetch = p.calls.find((c) => c.url.startsWith("/book/chapters/"));
  assert.equal(chapterFetch.url, "/book/chapters/ch01.txt");
  const sent = p.submitted();
  assert.equal(sent.map((s) => s.text).join(""), text, "a character was lost or repeated");
  assert.ok(sent.every((s) => s.voice === "piper_jenny"));
  assert.equal(p.audios.length, sent.length);
  assert.equal(p.segment(), `Segment ${sent.length} of ${sent.length}`);
  assert.match(p.coverage(), new RegExp(`${text.length.toLocaleString("en")} characters in ${sent.length} segments`));
  assert.equal(p.btn.innerText, "🔊 Narrate this session");
});

test("pressing the button again stops mid-chapter: the audio stops and nothing more is sent", async () => {
  const text = chapterText("ch01");
  const p = page({ voices: "pending", dataset: { chapter: "1", controls: "narrate-controls" }, chapter: text });
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  p.audios[0].end();
  await until(() => p.audios.length === 2 && !p.audios[1].paused && p.submitted().length === 3);
  p.btn.click();
  assert.equal(p.audios[1].paused, true);
  assert.equal(p.controls().style.display, "none");
  assert.equal(p.btn.innerText, "🔊 Narrate this session");
  for (let i = 0; i < 50; i++) await turn();
  assert.equal(p.submitted().length, 3, "nothing is sent after Stop");
  assert.equal(p.audios.length, 2);
});

test("a pushed narrate_chapter event starts that chapter's narrator", async () => {
  const text = chapterText("preface");
  const p = page({ voices: "pending", dataset: { chapter: "0", controls: "narrate-controls" }, chapter: text });
  for (const fn of p.listeners["phx:narrate_chapter"]) fn({ detail: { num: 0 } });
  await until(() => p.note().startsWith("Finished"));
  assert.ok(p.calls.some((c) => c.url === "/book/chapters/preface.txt"));
  assert.equal(p.submitted().map((s) => s.text).join(""), text);
});

test("leaving the page (hook destroyed) stops the narration", async () => {
  const p = page({ voices: "pending", dataset: { chapter: "1", controls: "narrate-controls" }, chapter: chapterText("ch01") });
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  p.hooks.Narrator.destroyed.call(p.hook);
  assert.equal(p.audios[0].paused, true);
});
