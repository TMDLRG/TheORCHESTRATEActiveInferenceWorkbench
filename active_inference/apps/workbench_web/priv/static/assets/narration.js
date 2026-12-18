// Narration: read a whole text aloud -- a session, or a whole chapter of 25,000 to
// 83,000 characters -- through the voice service's job API, with the browser's own
// voice as the fallback.  Used by the Narrator hook in app.js.
//
// One request for a whole chapter could not work: Phoenix gave up after 30 s, the
// service after about 150 s, and while it ran the service's single Piper worker was
// busy for minutes, so every other sentence queued behind it.  So the text is cut into
// segments of at most 1,000 characters at sentence or paragraph ends.  Each segment is
// one job (POST /speech/submit, then /speech/audio/:id until its WAV is ready); the
// next segment is synthesized while the current one plays, and the segments play back
// to back.  The page talks to Phoenix only; Phoenix adds the service's token.
//
// That keeps a chapter gap-free only while the voice makes speech faster than it plays.
// A voice slower than real time (XTTS on a CPU: 9x here, 18 December 2026) cannot: the
// service's voice list says which voices are `slow`, slowNotice() turns that into the
// warning the page shows before it reads, and while a segment is late the player reports
// the service's own estimate of the time left (waitingText) instead of silence.
//
// Loaded as a classic <script> before app.js (window.Narration); node tests require it.
(function (root) {
  "use strict";

  // About 65 s of speech; a Piper voice makes it in 3 to 6 s on the workshop machine.
  const SEGMENT_MAX = 1000;
  // A short first segment, so that speech starts after a second or two.
  const FIRST_SEGMENT_MAX = 250;
  // Some browser voices stop a long utterance part-way; one sentence or two at a time.
  const BROWSER_SEGMENT_MAX = 200;

  // Something a voice can say: a letter or a digit.  A segment without one is skipped.
  function speakable(text) {
    return /[\p{L}\p{N}]/u.test(text);
  }

  // The end (exclusive) of the last match of `re` in `w` that ends at or after `min`;
  // -1 if there is none.
  function lastEnd(re, w, min) {
    let best = -1;
    let m;
    re.lastIndex = 0;
    while ((m = re.exec(w)) !== null) {
      const end = m.index + m[0].length;
      if (end >= min) best = end;
      if (m[0].length === 0) re.lastIndex++;
    }
    return best;
  }

  // Where to end a segment that starts at `pos` and may be `limit` characters long:
  // after a paragraph (if that keeps at least half the room), else after the last
  // sentence, else after a clause, else at a space or line break; a hard cut only for
  // a run of `limit` characters without any space.  Whitespace after the cut point
  // stays with the segment before it.
  function bestCut(s, pos, limit) {
    const w = s.slice(pos, pos + limit);
    const lead = w.search(/\S/);
    if (lead < 0) return limit;
    const min = lead + 1;
    const para = lastEnd(/\n[ \t]*\n\s*/g, w, Math.max(min, Math.floor(limit / 2)));
    if (para > 0) return para;
    const sentence = lastEnd(/[.!?…]+["'”’)\]]*\s+/g, w, min);
    if (sentence > 0) return sentence;
    const clause = lastEnd(/[,;:–—]\s+/g, w, min);
    if (clause > 0) return clause;
    const space = lastEnd(/\s+/g, w, min);
    if (space > 0) return space;
    // Never split a surrogate pair (an emoji, say) between two segments.
    const code = w.charCodeAt(limit - 1);
    return code >= 0xd800 && code <= 0xdbff ? limit - 1 : limit;
  }

  // Cut `text` into segments of at most `max` characters (the first at most
  // `firstMax`).  The segments are consecutive slices of `text`: joined, they are
  // exactly `text`, so nothing is lost or read twice.
  function segment(text, opts) {
    const o = opts || {};
    const max = Math.max(20, o.max || SEGMENT_MAX);
    const firstMax = Math.max(20, Math.min(max, o.firstMax || max));
    const s = String(text == null ? "" : text);
    const out = [];
    let pos = 0;
    while (pos < s.length) {
      const limit = out.length === 0 ? firstMax : max;
      if (s.length - pos <= limit) {
        out.push(s.slice(pos));
        break;
      }
      const cut = bestCut(s, pos, limit);
      out.push(s.slice(pos, pos + cut));
      pos += cut;
    }
    return out;
  }

  // The segments the page sends to the voice service.
  function serviceSegments(text) {
    return segment(text, { max: SEGMENT_MAX, firstMax: FIRST_SEGMENT_MAX });
  }

  // ---- how fast the voices are (the voice list's fields) ----

  // Synthesis time per second of speech: the service's expected factor for the voice (its
  // measured median, or the measured default of its engine), else the measured one; null
  // when the list says nothing.
  function factorOf(v) {
    if (v && typeof v.expected_realtime_factor === "number") return v.expected_realtime_factor;
    if (v && typeof v.realtime_factor === "number") return v.realtime_factor;
    return null;
  }

  // "9", "3.5", "0.9": one decimal below 10.
  function formatFactor(f) {
    return f >= 10 ? String(Math.round(f)) : String(Math.round(f * 10) / 10);
  }

  // The voice of the list that makes speech fastest (the first of equals); null if the
  // list has no speeds.
  function fastestVoice(voices) {
    let best = null;
    let bestFactor = Infinity;
    for (const v of voices || []) {
      const f = factorOf(v);
      if (f !== null && f < bestFactor) {
        best = v;
        bestFactor = f;
      }
    }
    return best;
  }

  // What to tell the learner before reading with `chosen` (a short_name of the voice
  // list): null when the voice keeps up with real time; else { text, factor, switchTo }
  // where switchTo is the fastest voice if it keeps up ({ short_name, name }), or null.
  function slowNotice(chosen, voices) {
    const v = (voices || []).find((x) => x && x.short_name === chosen);
    if (!v || v.slow !== true) return null;
    const f = factorOf(v);
    const speed = f === null ? "" : ` (about ${formatFactor(f)}x)`;
    const lead =
      f !== null && f < 1
        ? `This voice only just keeps up with real time on this machine${speed}: there may be pauses between segments.`
        : `This voice is slower than real time on this machine${speed}: there will be pauses between segments.`;
    const fast = fastestVoice(voices);
    const better =
      fast && fast.short_name !== v.short_name && fast.slow !== true && factorOf(fast) < (f === null ? Infinity : f)
        ? fast
        : null;
    const name = better ? better.name || better.short_name : "";
    const tail = better
      ? ` A faster voice (${name}) reads a chapter without gaps.`
      : " No voice that keeps up with real time is installed.";
    return { text: lead + tail, factor: f, switchTo: better ? { short_name: better.short_name, name } : null };
  }

  // The status while a segment is not ready: `s` is a player state (index, total, etaMs).
  function waitingText(s) {
    const seg = `segment ${Math.min(s.index + 1, s.total)} of ${s.total}`;
    if (typeof s.etaMs !== "number") return `Waiting for the voice (${seg})`;
    if (s.etaMs <= 0) return `Waiting for the voice (${seg}, taking longer than the service estimated)`;
    return `Waiting for the voice (${seg}, about ${Math.max(1, Math.round(s.etaMs / 1000))} s to go)`;
  }

  // The status line of a player in the "preparing" phase.
  function preparingText(s) {
    const queued = s.detail === "queued" ? " (waiting for other speech to finish)" : "";
    if (s.index === 0) {
      // The first segment: nothing is playing yet.  A few seconds is not worth a number.
      const eta = typeof s.etaMs === "number" && s.etaMs >= 3000 ? ` (about ${Math.round(s.etaMs / 1000)} s to go)` : "";
      return "Preparing the voice…" + eta + queued;
    }
    return waitingText(s) + queued;
  }

  // Phoenix's /speech/* endpoints.  The methods return plain results and never throw
  // on an HTTP status (a network failure or an abort does throw).
  function httpApi(fetchImpl) {
    const f = fetchImpl || ((url, init) => root.fetch(url, init));
    const post = (url, body, signal) =>
      f(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body || {}),
        signal,
      });
    const retryAfter = (res) => Math.max(1, parseInt(res.headers.get("retry-after") || "2", 10) || 2);
    return {
      async submit(text, voice, signal) {
        const res = await post("/speech/submit", voice ? { text, voice } : { text }, signal);
        if (res.ok) return { ok: true, job: await res.json() };
        return { ok: false, status: res.status, retryAfter: res.status === 429 ? retryAfter(res) : 0 };
      },
      async audio(jobId, signal) {
        const res = await post(`/speech/audio/${encodeURIComponent(jobId)}`, {}, signal);
        if (res.status === 200) {
          const durationMs = parseInt(res.headers.get("x-duration-ms") || "0", 10) || 0;
          return { state: "done", blob: await res.blob(), durationMs };
        }
        if (res.status === 202) {
          const body = await res.json().catch(() => ({}));
          const pending = { state: "pending", status: body.status || "synthesizing" };
          // The service's own estimate of the time left, when it gives one.
          if (typeof body.remaining_ms === "number") pending.remainingMs = body.remaining_ms;
          return pending;
        }
        if (res.status === 429) return { state: "retry", retryAfter: retryAfter(res) };
        if (res.status === 404) return { state: "gone", status: 404 };
        return { state: "failed", status: res.status };
      },
      stop(jobId) {
        return post(`/speech/stop/${encodeURIComponent(jobId)}`, {}).catch(() => null);
      },
    };
  }

  class Stopped extends Error {}

  // Plays `segments` in order.
  //
  // opts:
  //   api         -- httpApi() (tests pass a double)
  //   voice       -- the voice service's voice id ("" = its default)
  //   makeAudio   -- (url) => an <audio>-like object: play(), pause(), events
  //   urls        -- { create(blob) -> url, revoke(url) } (URL.createObjectURL / revoke)
  //   speech, Utterance -- window.speechSynthesis and SpeechSynthesisUtterance, or null
  //   browserOnly -- start with the browser's voice (the voice service is known down)
  //   onUpdate    -- (state) => void, on every change of phase or segment
  //   lookahead   -- segments synthesized ahead of the one playing (default 1)
  //   startAt     -- the segment to start with (default 0): a voice switched mid-chapter
  //                  carries on where the last one was
  //   sleep       -- (ms) => Promise; tests pass one that does not wait
  //   now         -- () => ms since some start (default Date.now); tests pass a fake
  //
  // state: { phase: preparing | playing | paused | done | stopped | error,
  //          engine: service | browser, index, total, detail, note, audio,
  //          etaMs }   -- etaMs: the service's estimate of the time left until segment
  //                       `index` is ready, null when it gave none, 0 when it is overdue
  class Player {
    constructor(segments, opts) {
      const o = opts || {};
      this.segments = segments;
      this.api = o.api;
      this.voice = o.voice || "";
      this.makeAudio = o.makeAudio;
      this.urls = o.urls;
      this.speech = o.speech || null;
      this.Utterance = o.Utterance || null;
      this.onUpdate = o.onUpdate || (() => {});
      this.lookahead = o.lookahead === undefined ? 1 : o.lookahead;
      this.sleep = o.sleep || ((ms) => new Promise((resolve) => setTimeout(resolve, ms)));
      this.now = o.now || (() => Date.now());
      this.startAt = Math.max(0, Math.min(segments.length, Math.floor(o.startAt) || 0));
      this.engine = o.browserOnly ? "browser" : "service";
      this.note = o.browserOnly ? "The voice service is not available: your browser's voice reads instead." : "";
      this.index = this.startAt;
      this.etas = new Map(); // segment index -> { ms, at }: the service's estimate, and when it gave it
      this.phase = "idle";
      this.paused = false;
      this.stopped = false;
      this.finished = false;
      this.audio = null;
      this.jobs = []; // segment index -> promise of { blob } | { skip: true }
      // Submissions go out one after the other, so the service queues the segments in
      // order: a short first segment must not wait behind the second one.
      this.submitQueue = Promise.resolve();
      this.submitted = new Set(); // job ids whose audio this player has not fetched yet
      this.abort = typeof AbortController === "function" ? new AbortController() : null;
      this.wake = null; // ends the current segment's playback early (stop)
      this.resumeWaiter = null; // ends a wait while paused (resume, stop)
    }

    get active() {
      return !this.stopped && !this.finished;
    }

    start() {
      this.run().catch((err) => {
        if (!this.stopped) this.fail(`Narration stopped: ${err && err.message ? err.message : err}`);
      });
      return this;
    }

    update(phase, detail) {
      this.phase = phase;
      this.onUpdate({
        phase,
        engine: this.engine,
        index: this.index,
        total: this.segments.length,
        detail: detail || "",
        note: this.note,
        audio: this.audio,
        etaMs: this.etaLeft(this.index),
      });
    }

    // The service's last estimate for segment `k`, less the time since it was given.
    etaLeft(k) {
      const e = this.etas.get(k);
      return e ? Math.max(0, e.ms - (this.now() - e.at)) : null;
    }

    setEta(k, ms) {
      if (typeof ms === "number" && isFinite(ms) && ms >= 0) this.etas.set(k, { ms, at: this.now() });
    }

    async run() {
      const n = this.segments.length;
      for (let i = this.startAt; i < n; i++) {
        if (this.stopped) return;
        this.index = i;
        if (this.engine === "browser") {
          if (!(await this.speakBrowser(i))) return;
          continue;
        }
        let got;
        try {
          for (let k = i; k <= i + this.lookahead && k < n; k++) this.ensure(k);
          if (!this.jobs[i].ready) this.update("preparing");
          got = await this.jobs[i];
        } catch (err) {
          if (this.stopped) return;
          this.useBrowser(`The voice service did not answer (${err.message}): your browser's voice reads on from here.`);
          i--;
          continue;
        }
        this.jobs[i] = null;
        if (this.stopped) return;
        if (got.skip) continue;
        // Synthesize the next segment while this one plays.
        for (let k = i + 1; k <= i + this.lookahead && k < n; k++) this.ensure(k);
        if (!(await this.waitWhilePaused())) return;
        try {
          await this.playAudio(got.blob);
        } catch (err) {
          if (this.stopped) return;
          this.useBrowser(`This browser could not play the voice service's audio: your browser's voice reads on from here.`);
          i--;
        }
      }
      if (this.stopped) return;
      this.finished = true;
      this.update("done");
    }

    // Start fetching segment `k` (once).
    ensure(k) {
      if (this.jobs[k]) return;
      const p = this.fetchSegment(k);
      p.ready = false;
      p.then(() => (p.ready = true), () => {});
      this.jobs[k] = p;
    }

    async fetchSegment(k) {
      const text = this.segments[k];
      if (!speakable(text)) return { skip: true };
      const signal = this.abort ? this.abort.signal : undefined;
      for (let attempt = 0; ; attempt++) {
        const sub = await this.submitInOrder(text, signal);
        if (this.stopped) {
          // Stop came while this submission was on its way: stop the job it made.
          if (sub.ok) this.api.stop(sub.job.job_id);
          throw new Stopped("stopped");
        }
        if (!sub.ok) {
          // 429: our rate limit, or the service's queue is full; it says when to retry.
          if (sub.status === 429 && attempt < 30) {
            await this.sleep(sub.retryAfter * 1000);
            continue;
          }
          throw new Error(`HTTP ${sub.status}`);
        }
        const id = sub.job.job_id;
        this.submitted.add(id);
        this.setEta(k, sub.job.estimated_ms);
        let wait = 250;
        for (;;) {
          if (this.stopped) throw new Stopped("stopped");
          const a = await this.api.audio(id, signal);
          if (a.state === "done") {
            this.submitted.delete(id);
            this.etas.delete(k);
            return { blob: a.blob, durationMs: a.durationMs };
          }
          if (a.state === "pending") {
            this.setEta(k, a.remainingMs);
            if (k === this.index && this.phase === "preparing") this.update("preparing", a.status);
            await this.sleep(wait);
            wait = Math.min(1500, Math.round(wait * 1.5));
            continue;
          }
          if (a.state === "retry") {
            await this.sleep(a.retryAfter * 1000);
            continue;
          }
          this.submitted.delete(id);
          // The job expired (kept 5 minutes) or the service restarted: ask again, once.
          if (a.state === "gone" && attempt < 1) break;
          throw new Error(`HTTP ${a.status}`);
        }
      }
    }

    submitInOrder(text, signal) {
      const call = this.submitQueue.then(() =>
        this.stopped ? Promise.reject(new Stopped("stopped")) : this.api.submit(text, this.voice, signal)
      );
      this.submitQueue = call.then(
        () => {},
        () => {}
      );
      return call;
    }

    playAudio(blob) {
      return new Promise((resolve, reject) => {
        const url = this.urls.create(blob);
        const audio = this.makeAudio(url);
        let settled = false;
        const finish = (ok, err) => {
          if (settled) return;
          settled = true;
          this.wake = null;
          this.audio = null;
          this.urls.revoke(url);
          if (ok) resolve();
          else reject(err || new Error("audio error"));
        };
        audio.addEventListener("ended", () => finish(true));
        audio.addEventListener("error", () => finish(false));
        audio.addEventListener("pause", () => {
          if (!this.stopped && this.paused) this.update("paused");
        });
        audio.addEventListener("play", () => {
          if (!this.stopped) this.update("playing");
        });
        this.audio = audio;
        this.wake = () => finish(true);
        const started = audio.play();
        if (started && typeof started.catch === "function") started.catch((err) => finish(false, err));
      });
    }

    // Read segment `i` with the browser's voice, one short utterance at a time.
    // False when narration ended (stopped, or no browser voice).
    async speakBrowser(i) {
      if (!this.speech || !this.Utterance) {
        this.fail("Narration is not available: start the voice service, or use a browser that can speak.");
        return false;
      }
      for (const part of segment(this.segments[i], { max: BROWSER_SEGMENT_MAX })) {
        if (this.stopped) return false;
        if (!speakable(part)) continue;
        if (!(await this.waitWhilePaused())) return false;
        await new Promise((resolve) => {
          const u = new this.Utterance(part);
          u.rate = 1.0;
          u.onend = () => resolve();
          u.onerror = () => resolve();
          this.wake = resolve;
          this.update("playing");
          this.speech.speak(u);
        });
        this.wake = null;
      }
      return !this.stopped;
    }

    // Before a segment starts: wait while paused.  False once stopped.
    async waitWhilePaused() {
      while (this.paused && !this.stopped) {
        await new Promise((resolve) => (this.resumeWaiter = resolve));
        this.resumeWaiter = null;
      }
      return !this.stopped;
    }

    useBrowser(note) {
      this.engine = "browser";
      this.note = note;
      this.cancelJobs();
    }

    // Stop the jobs this player asked for and will not play.
    cancelJobs() {
      if (this.abort) this.abort.abort();
      this.abort = typeof AbortController === "function" ? new AbortController() : null;
      for (const id of this.submitted) this.api.stop(id);
      this.submitted.clear();
      this.jobs = [];
    }

    pause() {
      if (!this.active || this.paused) return;
      this.paused = true;
      if (this.audio) this.audio.pause();
      else if (this.engine === "browser" && this.speech) this.speech.pause();
      this.update("paused");
    }

    resume() {
      if (!this.active || !this.paused) return;
      this.paused = false;
      if (this.audio) {
        const p = this.audio.play();
        if (p && typeof p.catch === "function") p.catch(() => {});
      } else if (this.engine === "browser" && this.speech) {
        this.speech.resume();
      }
      if (this.resumeWaiter) this.resumeWaiter();
      this.update(this.audio || this.engine === "browser" ? "playing" : "preparing");
    }

    stop() {
      if (this.stopped) return;
      this.stopped = true;
      this.cancelJobs();
      if (this.audio) this.audio.pause();
      if (this.speech) this.speech.cancel();
      if (this.wake) this.wake();
      if (this.resumeWaiter) this.resumeWaiter();
      this.update("stopped");
    }

    fail(note) {
      this.note = note;
      this.stopped = true;
      this.cancelJobs();
      this.update("error");
    }
  }

  const api = {
    SEGMENT_MAX,
    FIRST_SEGMENT_MAX,
    BROWSER_SEGMENT_MAX,
    segment,
    serviceSegments,
    speakable,
    factorOf,
    fastestVoice,
    slowNotice,
    waitingText,
    preparingText,
    httpApi,
    Player,
  };
  root.Narration = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
})(typeof window !== "undefined" ? window : globalThis);
