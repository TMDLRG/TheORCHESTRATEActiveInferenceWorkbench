// The Narrator hook in app.js, run for real (with narration.js) against a small fake
// DOM, fetch, <audio> and speechSynthesis.
// Run: node --test test/js/narrator_hook.test.mjs (narration_js_test.exs runs it in mix test).
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const N = createRequire(import.meta.url)("../../priv/static/assets/narration.js");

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
// `onSubmit(body)` runs when a segment is submitted.  `p.late(jobId, { estimatedMs,
// remainingMs })` makes that job slow: the service answers 202 with the time it expects
// until `p.release(jobId)`.  `p.clock.t` is the page's Date.now(); the short sleeps of the
// player's polling are one turn, as in narration.test.mjs.
function page({ voices = "pending", dataset = {}, chapter = null, onSubmit = null } = {}) {
  const clock = { t: 1_000_000 };
  const lateJobs = new Map();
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
    if (url === "/speech/submit") {
      if (onSubmit) onSubmit(JSON.parse(init.body));
      const id = `job-${jobs++}`;
      const late = lateJobs.get(id);
      return json({ job_id: id, status: "queued", ...(late ? { estimated_ms: late.estimatedMs } : {}) });
    }
    if (url.startsWith("/speech/audio/")) {
      const id = url.slice("/speech/audio/".length);
      const late = lateJobs.get(id);
      if (late && !late.released) return json({ status: "synthesizing", remaining_ms: late.remainingMs }, 202);
      return new Response("RIFF" + id, { status: 200, headers: { "x-duration-ms": "900" } });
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
    // The voice-list timeout must not keep the test process alive; the player's polling
    // sleeps (at most 1.5 s, or a Retry-After) take one turn.
    setTimeout: (fn, ms) => {
      if (ms < 5000) return setImmediate(fn);
      const t = setTimeout(fn, ms);
      t.unref();
      return t;
    },
    clearTimeout,
    __now: () => clock.t,
    console,
  });
  vm.runInContext("Date.now = () => __now();", context);
  vm.runInContext(asset("narration.js"), context);
  vm.runInContext(asset("app.js"), context);

  const hook = { el: btn };
  const mounted = hooks.Narrator.mounted.call(hook);
  const controls = () => host.children[0] || btn.next;
  return {
    page: flags,
    clock,
    late: (id, cfg) => lateJobs.set(id, { released: false, ...cfg }),
    lateJob: (id) => lateJobs.get(id),
    release: (id) => (lateJobs.get(id).released = true),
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
    slow: () => controls().find("narrator-slow"),
    slowText: () => controls().find("narrator-slow-text").textContent,
    switchButton: () => controls().find("narrator-slow-switch"),
    voiceSelect: () => controls().children[3],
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

// ------------------------------------------------------------------ slow voices
//
// 18 December 2026 (CPU only, heavily loaded): Piper 20x faster than real time, XTTS-v2 9x
// slower.  The voice list says which voices are `slow`; the page warns before it reads
// with one, offers the fastest voice in one click, and says how long it is waiting.

const VOICES = [
  { short_name: "xtts_female_warm", name: "Claribel (XTTS)", engine: "xtts", slow: true, realtime_factor: null, expected_realtime_factor: 9 },
  { short_name: "piper_jenny", name: "Jenny (Piper)", engine: "piper", slow: false, realtime_factor: 0.054, expected_realtime_factor: 0.054 },
];
const XTTS_WARNING =
  "This voice is slower than real time on this machine (about 9x): there will be pauses between segments. " +
  "A faster voice (Jenny (Piper)) reads a chapter without gaps.";

// What the learner does with the select: choose a voice.
function choose(p, name) {
  for (const o of p.voiceSelect().children) o.selected = o.value === name;
  for (const fn of p.voiceSelect().listeners.change || []) fn({});
}
const listLoaded = (p) => until(() => p.voiceSelect().children.length === VOICES.length);

test("a slow voice is warned about before its first segment is asked for, and still reads", async () => {
  let atFirstSubmit = null;
  const p = page({
    voices: VOICES,
    dataset: { target: "#session-narration", controls: "narrate-controls", defaultVoice: "xtts_female_warm" },
    onSubmit: () => {
      atFirstSubmit ??= { display: p.slow().style.display, text: p.slowText(), button: p.switchButton().textContent };
    },
  });
  await listLoaded(p);
  assert.equal(p.voiceSelect().children[0].textContent, "Claribel (XTTS)  [xtts, slow]");
  assert.equal(p.voiceSelect().children[1].textContent, "Jenny (Piper)  [piper]");
  p.btn.click();
  await until(() => p.note().startsWith("Finished"));
  // Said first, with the one-click switch: not after the silence.
  assert.deepEqual(atFirstSubmit, { display: "flex", text: XTTS_WARNING, button: "Use Jenny (Piper) instead" });
  // The learner chose it: it is not refused.
  assert.deepEqual(p.submitted().map((s) => s.voice), ["xtts_female_warm"]);
  assert.equal(p.segment(), "Segment 1 of 1");
});

test("a voice that keeps up gets no warning", async () => {
  const p = page({ voices: VOICES, dataset: { target: "#session-narration", controls: "narrate-controls" } });
  await listLoaded(p);
  p.btn.click();
  await until(() => p.note().startsWith("Finished"));
  assert.equal(p.slow().style.display, "none");
  assert.equal(p.slowText(), "");
  assert.equal(p.switchButton().style.display, "none");
  assert.deepEqual(p.submitted().map((s) => s.voice), ["piper_jenny"]);
});

test("the warning follows the select while idle: choose a slow voice, then a fast one", async () => {
  const p = page({ voices: VOICES, dataset: { target: "#session-narration", controls: "narrate-controls" } });
  await listLoaded(p);
  p.btn.click();
  await until(() => p.note().startsWith("Finished"));
  choose(p, "xtts_female_warm");
  assert.equal(p.slow().style.display, "flex");
  assert.equal(p.slowText(), XTTS_WARNING);
  choose(p, "piper_jenny");
  assert.equal(p.slow().style.display, "none");
  // Choosing while idle only chooses: nothing is read until the button is pressed.
  assert.equal(p.submitted().length, 1);
});

test("one click switches a slow voice to the fastest one and carries on from the segment it was at", async () => {
  const text = chapterText("ch01");
  const segments = N.serviceSegments(text);
  const p = page({
    voices: VOICES,
    dataset: { chapter: "1", controls: "narrate-controls", defaultVoice: "xtts_female_warm" },
    chapter: text,
  });
  await listLoaded(p);
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  p.audios[0].end();
  await until(() => p.audios.length === 2 && !p.audios[1].paused && p.submitted().length === 3);
  assert.equal(p.slow().style.display, "flex");

  p.page.autoEnd = true; // what plays from now on ends by itself
  p.switchButton().click();
  assert.equal(p.audios[1].paused, true, "the slow voice's segment stopped at once");
  assert.equal(p.slow().style.display, "none", "the voice in use is a fast one");
  assert.equal(p.voiceSelect().children.find((o) => o.selected).value, "piper_jenny");
  await until(() => p.note().startsWith("Finished"));

  const sent = p.submitted();
  const slow = sent.filter((s) => s.voice === "xtts_female_warm").map((s) => s.text);
  const fast = sent.filter((s) => s.voice === "piper_jenny").map((s) => s.text);
  assert.deepEqual(slow, segments.slice(0, 3), "the slow voice made the first segment and two ahead");
  // The fast voice starts over at the segment that was playing (at most one segment is
  // heard twice) and reads the chapter to its last character.
  assert.deepEqual(fast, segments.slice(1));
  assert.equal(segments[0] + fast.join(""), text, "nothing before the switch is lost, nothing after is skipped");
  assert.equal(p.segment(), `Segment ${segments.length} of ${segments.length}`);
  assert.equal(p.btn.innerText, "🔊 Narrate this session");
});

test("choosing another voice in the select while reading switches the same way", async () => {
  const text = chapterText("ch01");
  const segments = N.serviceSegments(text);
  const p = page({
    voices: VOICES,
    dataset: { chapter: "1", controls: "narrate-controls", defaultVoice: "xtts_female_warm" },
    chapter: text,
  });
  await listLoaded(p);
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  p.page.autoEnd = true;
  choose(p, "piper_jenny");
  assert.equal(p.audios[0].paused, true);
  await until(() => p.note().startsWith("Finished"));
  const fast = p.submitted().filter((s) => s.voice === "piper_jenny").map((s) => s.text);
  assert.equal(fast.join(""), text, "switched at the first segment: the fast voice reads all of it");
});

test("a segment that is late is announced with the service's own estimate, then taking longer, then plays", async () => {
  const text = chapterText("ch01");
  const segments = N.serviceSegments(text);
  const p = page({
    voices: VOICES,
    dataset: { chapter: "1", controls: "narrate-controls", defaultVoice: "xtts_female_warm" },
    chapter: text,
  });
  p.late("job-1", { estimatedMs: 41_000, remainingMs: 41_000 });
  await listLoaded(p);
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  assert.equal(p.note(), "Narrating.");
  p.audios[0].end(); // the first segment is over; the second is still being made
  const waiting = (tail) => `Waiting for the voice (segment 2 of ${segments.length}, ${tail})`;
  await until(() => p.note() === waiting("about 41 s to go"));
  assert.equal(p.audios.length, 1, "nothing plays while it waits");
  assert.equal(p.segment(), `Segment 2 of ${segments.length}`);

  // The service's estimate runs out: no number is made up.
  p.lateJob("job-1").remainingMs = 0;
  await until(() => p.note() === waiting("taking longer than the service estimated"));

  p.release("job-1");
  await until(() => p.audios.length === 2 && !p.audios[1].paused);
  assert.equal(p.note(), "Narrating.");
  p.btn.click(); // Stop
  assert.equal(p.controls().style.display, "none");
});

test("a fast voice's next segment that is a moment late is still announced, without a number it does not have", async () => {
  const text = chapterText("ch01");
  const p = page({ voices: VOICES, dataset: { chapter: "1", controls: "narrate-controls" }, chapter: text });
  p.late("job-1", { estimatedMs: 0, remainingMs: 0 });
  delete p.lateJob("job-1").estimatedMs; // an older service: no estimates at all
  await listLoaded(p);
  p.page.autoEnd = false;
  p.btn.click();
  await until(() => p.audios.length === 1 && !p.audios[0].paused);
  p.audios[0].end();
  await until(() => p.note().startsWith("Waiting for the voice (segment 2 of"));
  p.release("job-1");
  await until(() => p.audios.length === 2);
  p.btn.click();
});
