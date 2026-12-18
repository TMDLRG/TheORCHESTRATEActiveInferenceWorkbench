// narration.js: the segmenter and the player that reads a whole chapter.
// Run: node --test test/js/narration.test.mjs (narration_js_test.exs runs it in mix test).
// No timers: the player's `sleep` is injected, and fake audio ends on the next turn.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { readFileSync } from "node:fs";

const N = createRequire(import.meta.url)("../../priv/static/assets/narration.js");
const CHAPTERS = ["preface", "ch01", "ch02", "ch03", "ch04", "ch05", "ch06", "ch07", "ch08", "ch09", "ch10"];
const chapter = (name) =>
  readFileSync(new URL(`../../priv/static/book/chapters/${name}.txt`, import.meta.url), "utf8");

const turn = () => new Promise((resolve) => setImmediate(resolve));
async function until(pred, tries = 20000) {
  for (let i = 0; i < tries; i++) {
    if (pred()) return;
    await turn();
  }
  throw new Error("the condition never held");
}

// ------------------------------------------------------------------ segmenting

test("every chapter is cut into segments that join back to exactly its text", () => {
  for (const name of CHAPTERS) {
    const text = chapter(name);
    const segs = N.serviceSegments(text);
    assert.equal(segs.join(""), text, `${name}: a character was lost or repeated`);
    assert.ok(segs.length > 1 || text.length <= N.FIRST_SEGMENT_MAX, name);
    assert.ok(segs[0].length <= N.FIRST_SEGMENT_MAX, `${name}: first segment ${segs[0].length}`);
    for (const [i, s] of segs.entries()) {
      assert.ok(s.length > 0 && s.length <= N.SEGMENT_MAX, `${name} #${i}: ${s.length} characters`);
      assert.ok(N.speakable(s), `${name} #${i} has nothing to say`);
      // No word is split between two segments.
      if (i < segs.length - 1) assert.match(s, /\s$/, `${name} #${i} ends inside a word`);
    }
  }
});

test("cuts after a paragraph, else a sentence, else a clause, else a space", () => {
  const para = "A".repeat(30) + ".\n\n" + "B b. ".repeat(20);
  assert.equal(N.segment(para, { max: 60 })[0], "A".repeat(30) + ".\n\n");

  const sentences = "One two three. Four five six. Seven eight nine ten eleven twelve.";
  assert.equal(N.segment(sentences, { max: 40 })[0], "One two three. Four five six. ");

  const clauses = "alpha beta gamma, delta epsilon zeta eta theta iota kappa";
  assert.equal(N.segment(clauses, { max: 30 })[0], "alpha beta gamma, ");

  const words = "alpha beta gamma delta epsilon zeta eta theta";
  assert.equal(N.segment(words, { max: 25 })[0], "alpha beta gamma delta ");

  const run = "x".repeat(50);
  assert.deepEqual(N.segment(run, { max: 20 }), ["x".repeat(20), "x".repeat(20), "x".repeat(10)]);
});

test("a short first segment, so speech starts quickly", () => {
  const text = "Short opening sentence here. ".repeat(100);
  const segs = N.segment(text, { max: 1000, firstMax: 250 });
  assert.ok(segs[0].length <= 250 && segs[0].length > 200, String(segs[0].length));
  assert.ok(segs[1].length > 900);
});

test("never splits an emoji (a surrogate pair) between segments", () => {
  const text = "\u{1F600}".repeat(30);
  const segs = N.segment(text, { max: 21 });
  assert.equal(segs.join(""), text);
  for (const s of segs) assert.doesNotMatch(s, /^[\uDC00-\uDFFF]|[\uD800-\uDBFF]$/);
});

test("random text always joins back exactly and stays within the limits", () => {
  let seed = 12345;
  const rand = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648) % n);
  const pieces = ["word", "Wörter", "x", "the", ".", "!", "?", ",", ";", ":", " ", "  ", "\n", "\n\n", "—", "…", "\u{1F600}", "”Q”"];
  for (let t = 0; t < 300; t++) {
    let text = "";
    const len = rand(400);
    for (let i = 0; i < len; i++) text += pieces[rand(pieces.length)];
    const max = 20 + rand(200);
    const firstMax = 20 + rand(max);
    const segs = N.segment(text, { max, firstMax });
    assert.equal(segs.join(""), text);
    segs.forEach((s, i) => assert.ok(s.length > 0 && s.length <= (i === 0 ? firstMax : max)));
  }
});

test("empty and whitespace-only text", () => {
  assert.deepEqual(N.segment(""), []);
  assert.deepEqual(N.segment("   \n "), ["   \n "]);
  assert.equal(N.speakable("   \n "), false);
  assert.equal(N.speakable(" 42 "), true);
});

// ------------------------------------------------------------------ the player

// A voice service double.  `pending(k)` = polls before segment k's job is done.
function fakeApi({ pending = () => 0, failSubmitAt = -1, throttleFirst = false, goneFirst = false } = {}) {
  const api = { submitted: [], stops: [], polls: 0, inService: new Set(), maxInService: 0 };
  const jobs = new Map();
  let throttled = !throttleFirst;
  let gone = !goneFirst;
  api.submit = async (text, voice) => {
    if (!throttled) {
      throttled = true;
      return { ok: false, status: 429, retryAfter: 2 };
    }
    const k = api.submitted.length;
    if (k === failSubmitAt) return { ok: false, status: 503 };
    const id = `job-${k}`;
    api.submitted.push({ id, text, voice });
    jobs.set(id, { text, polls: pending(k) });
    api.inService.add(id);
    api.maxInService = Math.max(api.maxInService, api.inService.size);
    return { ok: true, job: { job_id: id } };
  };
  api.audio = async (id) => {
    api.polls++;
    if (!gone) {
      gone = true;
      api.inService.delete(id);
      return { state: "gone", status: 404 };
    }
    const job = jobs.get(id);
    if (job.polls > 0) {
      job.polls--;
      return { state: "pending", status: "synthesizing" };
    }
    api.inService.delete(id);
    return { state: "done", blob: { text: job.text }, durationMs: 1000 };
  };
  api.stop = (id) => {
    api.stops.push(id);
    api.inService.delete(id);
  };
  return api;
}

// Fake <audio>: `auto` ends each segment on the next turn; otherwise call end().
function fakeAudio({ auto = true } = {}) {
  const made = [];
  const urls = new Map();
  let n = 0;
  return {
    made,
    urls: { create: (blob) => { const u = `blob:${n++}`; urls.set(u, blob); return u; }, revoke: (u) => urls.delete(u) },
    live: () => urls.size,
    makeAudio(url) {
      const listeners = {};
      const a = {
        text: urls.get(url).text,
        playing: false,
        plays: 0,
        pauses: 0,
        addEventListener: (t, fn) => (listeners[t] ??= []).push(fn),
        emit: (t) => (listeners[t] || []).forEach((fn) => fn({})),
        play() {
          a.playing = true;
          a.plays++;
          a.emit("play");
          if (auto) setImmediate(() => a.end());
          return Promise.resolve();
        },
        pause() {
          a.playing = false;
          a.pauses++;
          a.emit("pause");
        },
        end() {
          if (!a.playing) return;
          a.playing = false;
          a.emit("pause");
          a.emit("ended");
        },
      };
      made.push(a);
      return a;
    },
  };
}

function fakeSpeech() {
  const s = { spoken: [], cancelled: 0, paused: 0, resumed: 0 };
  s.speak = (u) => {
    s.spoken.push(u.text);
    setImmediate(() => u.onend && u.onend());
  };
  s.cancel = () => s.cancelled++;
  s.pause = () => s.paused++;
  s.resume = () => s.resumed++;
  class Utterance {
    constructor(text) {
      this.text = text;
    }
  }
  return { speech: s, Utterance };
}

function player(segments, opts) {
  const states = [];
  const sleeps = [];
  let resolveEnd;
  const ended = new Promise((resolve) => (resolveEnd = resolve));
  const p = new N.Player(segments, {
    sleep: async (ms) => {
      sleeps.push(ms);
      await turn();
    },
    onUpdate: (s) => {
      states.push(s);
      if (["done", "stopped", "error"].includes(s.phase)) resolveEnd(s);
    },
    ...opts,
  });
  return { p, states, sleeps, ended };
}

test("plays every segment of a chapter in order, back to back, even when later ones are ready first", async () => {
  const text = chapter("ch01");
  const segments = N.serviceSegments(text);
  // Every third segment takes a few polls: the one after it is often ready first.
  const api = fakeApi({ pending: (k) => (k % 3 === 0 ? 4 : 0) });
  const audio = fakeAudio();
  const { p, states, ended } = player(segments, { api, voice: "piper_amy", makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  const last = await ended;
  assert.equal(last.phase, "done");
  assert.equal(audio.made.map((a) => a.text).join(""), text, "played text differs from the chapter");
  assert.deepEqual(api.submitted.map((s) => s.text), segments);
  assert.ok(api.submitted.every((s) => s.voice === "piper_amy"));
  // The one playing (already fetched) plus at most one synthesized ahead.
  assert.ok(api.maxInService <= 2, `jobs at once: ${api.maxInService}`);
  assert.equal(audio.live(), 0, "every object URL was revoked");
  const playingIndexes = states.filter((s) => s.phase === "playing").map((s) => s.index);
  assert.deepEqual(playingIndexes, segments.map((_, i) => i));
  assert.ok(states.every((s) => s.total === segments.length));
});

test("segments are submitted one after the other, so the short first one is synthesized first", async () => {
  const segments = N.serviceSegments(chapter("ch01")).slice(0, 4);
  const api = fakeApi();
  const log = [];
  const submit = api.submit;
  api.submit = async (text, voice) => {
    const k = segments.indexOf(text);
    log.push(`call ${k}`);
    // The first submission is the slowest to be answered.
    for (let i = 0; i < (k === 0 ? 20 : 1); i++) await turn();
    const r = await submit(text, voice);
    log.push(`answered ${k}`);
    return r;
  };
  const audio = fakeAudio();
  const { p, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  assert.equal((await ended).phase, "done");
  assert.deepEqual(log.slice(0, 4), ["call 0", "answered 0", "call 1", "answered 1"]);
  assert.deepEqual(api.submitted.map((s) => s.text), segments, "the service queued them in order");
});

test("stop mid-chapter: the audio stops, the segment asked for ahead is stopped, nothing more is sent", async () => {
  const segments = N.serviceSegments(chapter("ch02"));
  // Segment 2 never finishes, so it is still in the service when Stop is pressed.
  const api = fakeApi({ pending: (k) => (k === 2 ? 1e9 : 0) });
  const audio = fakeAudio({ auto: false });
  const { speech, Utterance } = fakeSpeech();
  const { p, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls, speech, Utterance });
  p.start();
  await until(() => audio.made.length === 1 && audio.made[0].playing);
  audio.made[0].end();
  await until(() => audio.made.length === 2 && api.submitted.length === 3);
  const current = audio.made[1];
  assert.equal(current.text, segments[1]);
  p.stop();
  assert.equal((await ended).phase, "stopped");
  assert.equal(current.playing, false);
  assert.deepEqual(api.stops, ["job-2"]);
  assert.equal(speech.cancelled, 1);
  for (let i = 0; i < 50; i++) await turn();
  assert.equal(api.submitted.length, 3, "nothing is submitted after Stop");
  assert.equal(audio.made.length, 2, "nothing is played after Stop");
  assert.equal(p.active, false);
});

test("stop while a submission is on its way: the job it made is stopped too", async () => {
  const api = fakeApi();
  const submit = api.submit;
  let release;
  const gate = new Promise((resolve) => (release = resolve));
  api.submit = async (text, voice) => {
    await gate;
    return submit(text, voice);
  };
  const { p, ended } = player(["One. ", "Two. ", "Three."], { api, makeAudio: fakeAudio().makeAudio, urls: fakeAudio().urls });
  p.start();
  await turn();
  p.stop();
  release();
  assert.equal((await ended).phase, "stopped");
  for (let i = 0; i < 50; i++) await turn();
  assert.deepEqual(api.submitted.map((s) => s.id), ["job-0"], "the queued second submission was never sent");
  assert.deepEqual(api.stops, ["job-0"]);
});

test("pause holds the segment and the next one; resume carries on to the end", async () => {
  const segments = ["First sentence. ", "Second sentence. ", "Third sentence."];
  const api = fakeApi();
  const audio = fakeAudio({ auto: false });
  const { p, states, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  await until(() => audio.made.length === 1 && audio.made[0].playing);
  p.pause();
  assert.equal(audio.made[0].playing, false);
  assert.equal(states.at(-1).phase, "paused");
  p.resume();
  assert.equal(audio.made[0].playing, true);
  assert.equal(states.at(-1).phase, "playing");
  // Paused between segments: the next one waits for resume.
  p.pause();
  audio.made[0].playing = true; // it was at its very end
  audio.made[0].end();
  for (let i = 0; i < 50; i++) await turn();
  assert.equal(audio.made.length, 1, "the next segment did not start while paused");
  p.resume();
  await until(() => audio.made.length === 2 && audio.made[1].playing);
  audio.made[1].end();
  await until(() => audio.made.length === 3 && audio.made[2].playing);
  audio.made[2].end();
  assert.equal((await ended).phase, "done");
  assert.equal(audio.made.map((a) => a.text).join(""), segments.join(""));
});

test("if the voice service fails mid-chapter, the browser's voice reads the rest, all of it", async () => {
  const text = chapter("ch01");
  const segments = N.serviceSegments(text);
  const api = fakeApi({ failSubmitAt: 3 });
  const audio = fakeAudio();
  const { speech, Utterance } = fakeSpeech();
  const { p, states, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls, speech, Utterance });
  p.start();
  assert.equal((await ended).phase, "done");
  const byService = audio.made.map((a) => a.text);
  assert.deepEqual(byService, segments.slice(0, 3));
  assert.equal(byService.join("") + speech.spoken.join(""), text);
  assert.ok(speech.spoken.every((u) => u.length <= N.BROWSER_SEGMENT_MAX));
  const after = states.filter((s) => s.engine === "browser");
  assert.ok(after.length > 0 && after[0].note.includes("browser"), after[0] && after[0].note);
  assert.equal(after[0].index, 3, "the browser voice starts at the segment that failed");
});

test("with the voice service known to be down, the browser's voice reads the whole text in short utterances", async () => {
  const text = chapter("preface");
  const api = fakeApi();
  const { speech, Utterance } = fakeSpeech();
  const { p, states, ended } = player(N.serviceSegments(text), { api, speech, Utterance, browserOnly: true });
  p.start();
  assert.equal((await ended).phase, "done");
  assert.equal(api.submitted.length, 0);
  assert.equal(speech.spoken.join(""), text);
  assert.ok(speech.spoken.length > N.serviceSegments(text).length);
  assert.ok(speech.spoken.every((u) => u.length <= N.BROWSER_SEGMENT_MAX));
  assert.match(states[0].note, /voice service is not available/);
});

test("browser voice: pause waits between utterances, stop cancels", async () => {
  const { speech, Utterance } = fakeSpeech();
  speech.speak = (u) => speech.spoken.push(u.text); // utterances end only when told
  const segments = ["One. Two. Three."];
  const { p, ended } = player(segments, { api: fakeApi(), speech, Utterance, browserOnly: true });
  p.start();
  await until(() => speech.spoken.length === 1);
  p.pause();
  assert.equal(speech.paused, 1);
  p.resume();
  assert.equal(speech.resumed, 1);
  p.stop();
  assert.equal((await ended).phase, "stopped");
  assert.equal(speech.cancelled, 1);
});

test("no voice service and no browser voice: an error note, not a crash", async () => {
  const { p, ended } = player(["Hello there."], { api: fakeApi({ failSubmitAt: 0 }), makeAudio: fakeAudio().makeAudio, urls: fakeAudio().urls });
  p.start();
  const last = await ended;
  assert.equal(last.phase, "error");
  assert.match(last.note, /not available/);
});

test("a busy service or the rate limit (429) is waited out, as its Retry-After says", async () => {
  const segments = ["One. ", "Two. ", "Three."];
  const api = fakeApi({ throttleFirst: true });
  const audio = fakeAudio();
  const { p, sleeps, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  assert.equal((await ended).phase, "done");
  assert.ok(sleeps.includes(2000), JSON.stringify(sleeps));
  assert.equal(audio.made.map((a) => a.text).join(""), segments.join(""));
});

test("a job that expired before its audio was fetched (404) is asked for again", async () => {
  const segments = ["One. ", "Two."];
  const api = fakeApi({ goneFirst: true });
  const audio = fakeAudio();
  const { p, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  assert.equal((await ended).phase, "done");
  assert.equal(audio.made.map((a) => a.text).join(""), segments.join(""));
  assert.equal(api.submitted.filter((s) => s.text === "One. ").length, 2);
});

test("a segment with nothing to say is not sent", async () => {
  const api = fakeApi();
  const audio = fakeAudio();
  const { p, ended } = player(["Hello. ", " \n ", "World."], { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  assert.equal((await ended).phase, "done");
  assert.deepEqual(api.submitted.map((s) => s.text), ["Hello. ", "World."]);
});

test("httpApi maps Phoenix's answers", async () => {
  const calls = [];
  const answers = {
    "/speech/submit": () => new Response(JSON.stringify({ job_id: "abc" }), { status: 200 }),
    "/speech/audio/pending": () => new Response(JSON.stringify({ status: "queued" }), { status: 202 }),
    "/speech/audio/done": () => new Response("RIFF", { status: 200, headers: { "x-duration-ms": "1500" } }),
    "/speech/audio/busy": () => new Response("{}", { status: 429, headers: { "retry-after": "3" } }),
    "/speech/audio/gone": () => new Response("{}", { status: 404 }),
    "/speech/audio/bad": () => new Response("{}", { status: 502 }),
    "/speech/stop/abc": () => new Response("{}", { status: 200 }),
  };
  const api = N.httpApi(async (url, init) => {
    calls.push([url, init.method, init.headers["Content-Type"], init.body]);
    return answers[url]();
  });
  assert.deepEqual(await api.submit("Hi.", "piper_amy"), { ok: true, job: { job_id: "abc" } });
  assert.deepEqual(calls[0], ["/speech/submit", "POST", "application/json", JSON.stringify({ text: "Hi.", voice: "piper_amy" })]);
  assert.deepEqual(await api.audio("pending"), { state: "pending", status: "queued" });
  const done = await api.audio("done");
  assert.equal(done.state, "done");
  assert.equal(done.durationMs, 1500);
  assert.equal(await done.blob.text(), "RIFF");
  assert.deepEqual(await api.audio("busy"), { state: "retry", retryAfter: 3 });
  assert.deepEqual(await api.audio("gone"), { state: "gone", status: 404 });
  assert.deepEqual(await api.audio("bad"), { state: "failed", status: 502 });
  await api.stop("abc");
  assert.deepEqual(calls.at(-1).slice(0, 2), ["/speech/stop/abc", "POST"]);
});

// ------------------------------------------------------------------ slow voices
//
// 18 December 2026, one machine, CPU only and heavily loaded: Piper made 57.8 s of speech in
// 3.12 s; XTTS-v2 made 67.5 s in 609.5 s (9x real time).  A chapter read with a voice like
// that has minutes of silence between segments unless the page says what is going on.

const VOICES = [
  { short_name: "piper_amy", name: "Amy (Piper)", engine: "piper", slow: false, realtime_factor: null, expected_realtime_factor: 0.06 },
  { short_name: "piper_jenny", name: "Jenny (Piper)", engine: "piper", slow: false, realtime_factor: 0.054, expected_realtime_factor: 0.054 },
  { short_name: "xtts_female_warm", name: "Claribel (XTTS)", engine: "xtts", slow: true, realtime_factor: null, expected_realtime_factor: 9 },
];

test("a slow voice is warned about before it reads, naming the fastest voice of the list", () => {
  const notice = N.slowNotice("xtts_female_warm", VOICES);
  assert.equal(
    notice.text,
    "This voice is slower than real time on this machine (about 9x): there will be pauses between segments. " +
      "A faster voice (Jenny (Piper)) reads a chapter without gaps."
  );
  // The fastest by the service's numbers (0.054 measured), not the first of the list.
  assert.deepEqual(notice.switchTo, { short_name: "piper_jenny", name: "Jenny (Piper)" });
  assert.equal(notice.factor, 9);
});

test("a voice that keeps up gets no warning, and neither does a voice the list says nothing about", () => {
  assert.equal(N.slowNotice("piper_jenny", VOICES), null);
  assert.equal(N.slowNotice("not_in_the_list", VOICES), null);
  assert.equal(N.slowNotice("xtts_female_warm", []), null, "the list has not arrived");
  // An older service that does not report speeds: no `slow` at all.
  assert.equal(N.slowNotice("piper_amy", [{ short_name: "piper_amy", name: "Amy" }]), null);
});

test("the factor is shown as the service measured it", () => {
  const voices = (f) => [
    { short_name: "a", name: "A", slow: true, expected_realtime_factor: f },
    { short_name: "b", name: "B", slow: false, expected_realtime_factor: 0.05 },
  ];
  assert.match(N.slowNotice("a", voices(3.47)).text, /\(about 3\.5x\)/);
  assert.match(N.slowNotice("a", voices(12.4)).text, /\(about 12x\)/);
  assert.match(N.slowNotice("a", voices(1)).text, /slower than real time on this machine \(about 1x\)/);
  // The service's own measured number is used when it gives no expected one.
  const measuredOnly = [{ short_name: "a", name: "A", slow: true, realtime_factor: 4 }, voices(1)[1]];
  assert.match(N.slowNotice("a", measuredOnly).text, /\(about 4x\)/);
  // Between 0.8 and 1 it is not slower than real time: it only just keeps up.
  const close = N.slowNotice("a", voices(0.9)).text;
  assert.match(close, /^This voice only just keeps up with real time on this machine \(about 0\.9x\): there may be pauses/);
  assert.doesNotMatch(close, /slower than real time/);
});

test("with no faster voice installed it says so and offers no switch", () => {
  const onlySlow = [VOICES[2], { short_name: "xtts_male_calm", name: "Damien (XTTS)", slow: true, expected_realtime_factor: 9.5 }];
  const notice = N.slowNotice("xtts_male_calm", onlySlow);
  assert.equal(notice.switchTo, null);
  assert.match(notice.text, /No voice that keeps up with real time is installed\.$/);
  assert.doesNotMatch(notice.text, /reads a chapter without gaps/);
  // The fastest voice is itself the slow one: nothing to switch to.
  assert.equal(N.slowNotice("xtts_female_warm", onlySlow).switchTo, null);
});

test("fastestVoice follows the numbers, not the order of the list", () => {
  assert.equal(N.fastestVoice(VOICES).short_name, "piper_jenny");
  assert.equal(N.fastestVoice([{ short_name: "x" }]), null, "no speeds: no answer");
  assert.equal(N.fastestVoice([]), null);
});

test("waiting text: the segment and the service's estimate; overdue and unknown say so", () => {
  const at = (etaMs) => N.waitingText({ index: 4, total: 31, etaMs });
  assert.equal(at(41_400), "Waiting for the voice (segment 5 of 31, about 41 s to go)");
  assert.equal(at(300), "Waiting for the voice (segment 5 of 31, about 1 s to go)");
  assert.equal(at(0), "Waiting for the voice (segment 5 of 31, taking longer than the service estimated)");
  assert.equal(at(null), "Waiting for the voice (segment 5 of 31)");
  assert.equal(N.waitingText({ index: 9, total: 3, etaMs: null }), "Waiting for the voice (segment 3 of 3)");
});

test("the first segment says 'preparing', with the estimate only when it is worth a number", () => {
  const first = (etaMs, detail) => N.preparingText({ index: 0, total: 9, etaMs, detail });
  assert.equal(first(263_000), "Preparing the voice… (about 263 s to go)");
  assert.equal(first(1_500), "Preparing the voice…");
  assert.equal(first(null, "queued"), "Preparing the voice… (waiting for other speech to finish)");
  assert.equal(
    N.preparingText({ index: 2, total: 9, etaMs: 50_000, detail: "queued" }),
    "Waiting for the voice (segment 3 of 9, about 50 s to go) (waiting for other speech to finish)"
  );
});

// A voice service double whose segment `late` is slow: it is pending, with the service's
// estimate (`api.remaining`), until `api.release()`.  The others are ready at once.
function lateApi({ late, estimatedMs }) {
  const api = { submitted: [], stops: [], remaining: estimatedMs, released: false };
  const text = new Map();
  api.submit = async (t, voice) => {
    const k = api.submitted.length;
    const id = `job-${k}`;
    api.submitted.push({ id, text: t, voice });
    text.set(id, t);
    return { ok: true, job: { job_id: id, estimated_ms: k === late ? estimatedMs : 400 } };
  };
  api.audio = async (id) => {
    if (id === `job-${late}` && !api.released) return { state: "pending", status: "synthesizing", remainingMs: api.remaining };
    return { state: "done", blob: { text: text.get(id) }, durationMs: 1000 };
  };
  api.stop = (id) => api.stops.push(id);
  api.release = () => (api.released = true);
  return api;
}

test("when the next segment is not ready as the current one ends, the page says how long, not silence", async () => {
  const segments = ["First sentence. ", "Second sentence, made slowly. ", "Third sentence."];
  const api = lateApi({ late: 1, estimatedMs: 90_000 });
  const audio = fakeAudio({ auto: false });
  const clock = { t: 0 };
  const { p, states, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls, now: () => clock.t });
  const waiting = () => states.filter((s) => s.phase === "preparing" && s.index === 1).map((s) => N.preparingText(s));
  p.start();
  await until(() => audio.made.length === 1 && audio.made[0].playing);
  audio.made[0].end(); // the first segment is over; the second is still being made
  await until(() => waiting().length > 0);
  // Its own estimate, as the service gave it when the job was queued.
  assert.equal(waiting().at(-1), "Waiting for the voice (segment 2 of 3, about 90 s to go)");

  // 30 s later the service's own estimate is 55 s: that is what the page shows.
  clock.t += 30_000;
  api.remaining = 55_000;
  await until(() => waiting().at(-1) === "Waiting for the voice (segment 2 of 3, about 55 s to go)");

  // Past the estimate the service says 0: the page does not claim a time.
  clock.t += 60_000;
  api.remaining = 0;
  await until(() => waiting().at(-1).endsWith("taking longer than the service estimated)"));
  assert.equal(audio.made.length, 1, "nothing plays while it waits");
  assert.equal(states.at(-1).phase, "preparing");

  api.release();
  await until(() => audio.made.length === 2 && audio.made[1].playing);
  assert.equal(states.at(-1).phase, "playing");
  audio.made[1].end();
  await until(() => audio.made.length === 3 && audio.made[2].playing);
  audio.made[2].end();
  assert.equal((await ended).phase, "done");
  assert.equal(audio.made.map((a) => a.text).join(""), segments.join(""));
});

test("the estimate runs down between the service's answers", async () => {
  const api = lateApi({ late: 1, estimatedMs: 120_000 });
  api.remaining = undefined; // the service answered only once, when it queued the job
  const audio = fakeAudio({ auto: false });
  const clock = { t: 5_000 };
  const { p, states } = player(["One. ", "Two. "], { api, makeAudio: audio.makeAudio, urls: audio.urls, now: () => clock.t });
  p.start();
  await until(() => audio.made.length === 1 && audio.made[0].playing);
  clock.t += 45_000; // the first segment played for 45 s; the service has not been asked again
  audio.made[0].end();
  await until(() => states.some((s) => s.phase === "preparing" && s.index === 1));
  const eta = states.filter((s) => s.phase === "preparing" && s.index === 1).at(-1).etaMs;
  assert.ok(eta <= 75_000 && eta >= 0, String(eta));
  p.stop();
});

test("a service that gives no estimate leaves the wait unnumbered, not invented", async () => {
  const api = lateApi({ late: 1, estimatedMs: 0 });
  const submit = api.submit;
  api.submit = async (t, voice) => {
    const r = await submit(t, voice);
    delete r.job.estimated_ms;
    return r;
  };
  const audioWithEstimate = api.audio;
  api.audio = async (id) => {
    const a = await audioWithEstimate(id);
    delete a.remainingMs;
    return a;
  };
  const audio = fakeAudio({ auto: false });
  const { p, states } = player(["One. ", "Two. "], { api, makeAudio: audio.makeAudio, urls: audio.urls });
  p.start();
  await until(() => audio.made.length === 1 && audio.made[0].playing);
  audio.made[0].end();
  await until(() => states.some((s) => s.phase === "preparing" && s.index === 1));
  const s = states.filter((x) => x.phase === "preparing" && x.index === 1).at(-1);
  assert.equal(s.etaMs, null);
  assert.equal(N.waitingText(s), "Waiting for the voice (segment 2 of 2)");
  p.stop();
});

test("startAt: a player started part-way reads from there to the end, and nothing before", async () => {
  const segments = ["One. ", "Two. ", "Three. ", "Four."];
  const api = fakeApi();
  const audio = fakeAudio();
  const { p, states, ended } = player(segments, { api, makeAudio: audio.makeAudio, urls: audio.urls, startAt: 2 });
  assert.equal(p.index, 2);
  p.start();
  assert.equal((await ended).phase, "done");
  assert.deepEqual(api.submitted.map((s) => s.text), ["Three. ", "Four."]);
  assert.equal(audio.made.map((a) => a.text).join(""), "Three. Four.");
  assert.deepEqual(states.filter((s) => s.phase === "playing").map((s) => s.index), [2, 3]);
  // Out of range or nonsense: from the start, or nothing left to read.
  assert.equal(player(segments, { api, startAt: -4 }).p.startAt, 0);
  assert.equal(player(segments, { api, startAt: "x" }).p.startAt, 0);
  assert.equal(player(segments, { api, startAt: 99 }).p.startAt, segments.length);
});

test("httpApi passes on the service's estimate of the time left, only when it is a number", async () => {
  const answers = {
    "/speech/audio/est": () => new Response(JSON.stringify({ status: "synthesizing", remaining_ms: 41000 }), { status: 202 }),
    "/speech/audio/zero": () => new Response(JSON.stringify({ status: "queued", remaining_ms: 0 }), { status: 202 }),
    "/speech/audio/junk": () => new Response(JSON.stringify({ status: "queued", remaining_ms: "soon" }), { status: 202 }),
  };
  const api = N.httpApi(async (url) => answers[url]());
  assert.deepEqual(await api.audio("est"), { state: "pending", status: "synthesizing", remainingMs: 41000 });
  assert.deepEqual(await api.audio("zero"), { state: "pending", status: "queued", remainingMs: 0 });
  assert.deepEqual(await api.audio("junk"), { state: "pending", status: "queued" });
});
