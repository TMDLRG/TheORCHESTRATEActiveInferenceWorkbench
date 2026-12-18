// Plan §12 Phase 7 — Phoenix LiveView bootstrap + composition canvas hook.
//
// Loaded as a classic <script> tag; `Phoenix.Socket` and
// `Phoenix.LiveView.LiveSocket` are expected to be on window via the
// previously-loaded phoenix / phoenix_live_view scripts.
(function () {
  const csrfToken = document
    .querySelector("meta[name='csrf-token']")
    .getAttribute("content");

  // -------- PodcastSegment: clamp playback to [data-start, data-end] --------
  const PodcastSegment = {
    mounted() {
      const el = this.el;
      const startS = parseFloat(el.dataset.start || "0");
      const endStr = (el.dataset.end || "").trim();
      const endS = endStr === "" ? Infinity : parseFloat(endStr);
      let seeded = false;

      const seedStart = () => {
        if (!seeded && isFinite(el.duration)) {
          try { el.currentTime = startS; } catch (_) {}
          seeded = true;
        }
      };
      el.addEventListener("loadedmetadata", seedStart);
      el.addEventListener("play", seedStart);
      el.addEventListener("timeupdate", () => {
        if (el.currentTime < startS - 0.2) {
          try { el.currentTime = startS; } catch (_) {}
        }
        if (isFinite(endS) && el.currentTime >= endS) {
          el.pause();
          try { el.currentTime = startS; } catch (_) {}
        }
      });
    },
  };

  // -------- Narrator: read a text aloud, all of it, with Play/Pause/Stop. --------
  // The text is a block of the page (a session's narration) or a whole chapter's
  // text; narration.js cuts it into segments, has the voice service synthesize them
  // one job at a time (the next while the current one plays) and plays them back to
  // back, or reads them with the browser's own voice when the service is down.
  //
  // Element attrs:
  //   phx-hook="Narrator"
  //   data-target="CSS selector for the text to narrate"   (or)
  //   data-chapter="N"                    the whole text of chapter N (0 = preface)
  //   data-controls="id"                  where the controls go (phx-update="ignore")
  //   data-default-voice="piper_jenny"    (optional)
  //
  // Controls:
  //   [▶ Resume] [⏸ Pause] [⏹ Stop]  voice: [select]  Segment 3 of 31  [progress]  00:12 / 01:05
  //   a status line (preparing the voice, waiting for it, browser voice, finished), what
  //   is read, and, for a voice the service says is slower than real time, a warning with
  //   a button that switches to the fastest voice (and carries on from the segment it was
  //   at).  The select is the NARRATION voice: this page has no other voice control.

  // The chapter's text as served from priv/static (the preface is chapter 0, #77).
  const chapterTextUrl = (num) =>
    num === 0 ? "/book/chapters/preface.txt" : `/book/chapters/ch${String(num).padStart(2, "0")}.txt`;

  const Narrator = {
    mounted() {
      const N = window.Narration;
      const btn = this.el;
      const labelIdle = (btn.innerText || "").trim() || "🔊 Narrate";
      btn.dataset.labelIdle = labelIdle;
      const labelActive = "⏹ Stop narration";

      const wrap = document.createElement("div");
      wrap.className = "narrator-controls";
      wrap.style.cssText =
        "display:none; gap:8px; align-items:center; margin-top:6px; flex-wrap:wrap;" +
        "font-family:ui-monospace,Menlo,monospace; font-size:12px; color:#9cb0d6;";
      const host = btn.dataset.controls ? document.getElementById(btn.dataset.controls) : null;
      if (host) host.appendChild(wrap);
      else btn.insertAdjacentElement("afterend", wrap);

      const mkBtn = (t, handler) => {
        const b = document.createElement("button");
        b.type = "button";
        b.textContent = t;
        b.style.cssText =
          "padding:4px 10px; border-radius:5px; border:1px solid #263257; background:transparent;" +
          "color:#9cb0d6; cursor:pointer; font-family:inherit; font-size:11px;";
        b.addEventListener("click", handler);
        return b;
      };

      let player = null;
      let active = false; // from the click until stopped, finished or failed
      let current = null; // { segments } of the narration that is running
      let voiceList = []; // /speech/voices, with each voice's `slow` and realtime factors
      let rafId = null;
      // "loading" until /speech/voices answers, then "ok" or "down".
      let voiceState = "loading";
      let runId = 0;

      const playBtn = mkBtn("▶ Resume", () => player && player.resume());
      const pauseBtn = mkBtn("⏸ Pause", () => player && player.pause());
      const stopBtn = mkBtn("⏹ Stop", () => stopNarration());

      const wantedVoice = btn.dataset.defaultVoice || "piper_jenny";
      const voiceSel = document.createElement("select");
      voiceSel.setAttribute("aria-label", "Narrator voice");
      voiceSel.style.cssText =
        "background:#121a33; color:#e8ecf1; border:1px solid #263257;" +
        "border-radius:5px; padding:3px 6px; font-family:inherit; font-size:11px;";
      const placeholder = document.createElement("option");
      placeholder.value = wantedVoice;
      placeholder.textContent = "Default voice (loading the list…)";
      voiceSel.appendChild(placeholder);

      const segEl = document.createElement("span");
      segEl.className = "narrator-segment";
      segEl.style.cssText = "font-variant-numeric:tabular-nums;";

      const progWrap = document.createElement("div");
      progWrap.style.cssText = "flex:1 1 120px; min-width:80px; height:6px; background:#121a33;" +
        "border:1px solid #263257; border-radius:4px; overflow:hidden;";
      const progBar = document.createElement("div");
      progBar.style.cssText = "height:100%; width:0%; background:#b3863a; transition:width 0.25s linear;";
      progWrap.appendChild(progBar);

      const timeEl = document.createElement("span");
      timeEl.style.cssText = "min-width:70px; text-align:right; font-variant-numeric:tabular-nums;";
      timeEl.textContent = "00:00 / 00:00";

      const noteEl = document.createElement("div");
      noteEl.className = "narrator-note";
      noteEl.setAttribute("role", "status");
      noteEl.style.cssText = "flex:1 1 100%;";

      // What is read: always the whole text (no part of it is cut off).
      const coverEl = document.createElement("div");
      coverEl.className = "narrator-coverage";
      coverEl.style.cssText = "flex:1 1 100%; color:#6f82ad;";

      // Shown when the chosen voice is slower than real time: before the first segment is
      // asked for, and for as long as that voice is the chosen one.
      const slowEl = document.createElement("div");
      slowEl.className = "narrator-slow";
      slowEl.setAttribute("role", "status");
      slowEl.style.cssText = "flex:1 1 100%; display:none; gap:8px; align-items:center; flex-wrap:wrap; color:#e0b66a;";
      const slowText = document.createElement("span");
      slowText.className = "narrator-slow-text";
      let slowFix = null; // the voice the button switches to
      const slowBtn = mkBtn("", () => slowFix && switchTo(slowFix.short_name));
      slowBtn.className = "narrator-slow-switch";
      slowEl.appendChild(slowText);
      slowEl.appendChild(slowBtn);

      for (const el of [playBtn, pauseBtn, stopBtn, voiceSel, segEl, progWrap, timeEl, noteEl, coverEl, slowEl])
        wrap.appendChild(el);

      const fmt = (s) => {
        if (!isFinite(s)) return "--:--";
        const m = Math.floor(s / 60), r = Math.floor(s % 60);
        return `${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
      };

      let shown = { index: 0, total: 0 };
      const tick = () => {
        const audio = player && player.audio;
        const dur = (audio && audio.duration) || 0;
        const cur = (audio && audio.currentTime) || 0;
        const frac = dur > 0 ? Math.min(1, cur / dur) : 0;
        progBar.style.width = shown.total ? `${Math.min(100, ((shown.index + frac) / shown.total) * 100)}%` : "0%";
        timeEl.textContent = audio ? `${fmt(cur)} / ${fmt(dur)}` : "";
        rafId = requestAnimationFrame(tick);
      };

      const setNote = (text) => { noteEl.textContent = text; };

      const render = (s) => {
        shown = s;
        segEl.textContent = s.total ? `Segment ${Math.min(s.index + 1, s.total)} of ${s.total}` : "";
        const browser = s.engine === "browser";
        if (s.phase === "preparing") {
          // The first segment, or the next one when it is not ready as the last one
          // ends: say so, with the service's own estimate, instead of silence.
          setNote(N.preparingText(s));
        } else if (s.phase === "playing") {
          setNote(browser ? s.note || "Reading with your browser's voice." : "Narrating.");
        } else if (s.phase === "paused") {
          setNote("Paused.");
        } else if (s.phase === "done") {
          setNote("Finished: the whole text was read.");
          ended();
        } else if (s.phase === "error") {
          setNote(s.note);
          ended();
        }
      };

      // The narration is over (finished or failed); the controls stay with the note.
      const ended = () => {
        active = false;
        if (rafId) cancelAnimationFrame(rafId);
        rafId = null;
        if (shown.phase === "done") progBar.style.width = "100%";
        btn.innerText = labelIdle;
      };

      const updateSlowNotice = () => {
        const notice = N.slowNotice(voiceSel.value, voiceList);
        slowFix = notice && notice.switchTo;
        slowText.textContent = notice ? notice.text : "";
        slowBtn.textContent = slowFix ? `Use ${slowFix.name} instead` : "";
        slowBtn.style.display = slowFix ? "" : "none";
        slowEl.style.display = notice ? "flex" : "none";
      };

      // Narrate (the rest of) the text with the chosen voice, from segment `startAt`.
      const launch = (segments, startAt) => {
        const p = new N.Player(segments, {
          api: N.httpApi(),
          voice: voiceSel.value,
          startAt,
          makeAudio: (url) => new Audio(url),
          urls: { create: (blob) => URL.createObjectURL(blob), revoke: (url) => URL.revokeObjectURL(url) },
          speech: window.speechSynthesis || null,
          Utterance: window.SpeechSynthesisUtterance || null,
          // The voice list failed: the service is down, read with the browser's voice
          // at once.  Still loading: try the service, and fall back if it fails.
          browserOnly: voiceState === "down",
          // A player that was replaced (voice switched) no longer speaks to the page.
          onUpdate: (s) => {
            if (player === p) render(s);
          },
        });
        player = p;
        if (!rafId) rafId = requestAnimationFrame(tick);
        p.start();
      };

      // Use `name` from now on.  While narrating, the voice changes at the segment being
      // waited for or played (it starts over, so at most one segment is read twice, never
      // skipped).
      const switchTo = (name) => {
        for (const o of voiceSel.children) o.selected = o.value === name;
        voiceSel.value = name;
        if (active && player && current) {
          const at = player.index;
          const old = player;
          player = null;
          old.stop();
          launch(current.segments, at);
        }
        updateSlowNotice();
      };

      voiceSel.addEventListener("change", () => switchTo(voiceSel.value));

      const stopNarration = () => {
        runId++;
        active = false;
        current = null;
        if (player) player.stop();
        player = null;
        if (rafId) cancelAnimationFrame(rafId);
        rafId = null;
        wrap.style.display = "none";
        btn.innerText = labelIdle;
      };

      const readText = async () => {
        const num = btn.dataset.chapter;
        if (num !== undefined && num !== "") {
          const res = await fetch(chapterTextUrl(parseInt(num, 10)));
          if (!res.ok) throw new Error("The chapter text is not available (mix workbench_web.chunk_book makes it).");
          return await res.text();
        }
        const sel = btn.dataset.target;
        const target = sel ? document.querySelector(sel) : document.body;
        return target ? target.innerText.trim() : "";
      };

      const startNarration = async () => {
        stopNarration();
        const run = ++runId;
        active = true;
        shown = { index: 0, total: 0 };
        wrap.style.display = "flex";
        btn.innerText = labelActive;
        // Before anything is asked of the voice service: a slow voice is said to be slow.
        updateSlowNotice();
        segEl.textContent = "";
        timeEl.textContent = "";
        coverEl.textContent = "";
        progBar.style.width = "0%";
        setNote("Loading the text…");
        let text;
        try {
          text = await readText();
        } catch (err) {
          if (run === runId) { setNote(err.message); ended(); }
          return;
        }
        if (run !== runId) return;
        if (!N.speakable(text)) { setNote("There is nothing to read."); ended(); return; }
        const segments = N.serviceSegments(text);
        coverEl.textContent =
          `Reads the whole text, start to end: ${text.length.toLocaleString("en")} characters ` +
          `in ${segments.length} segment${segments.length === 1 ? "" : "s"} of at most ` +
          `${N.SEGMENT_MAX.toLocaleString("en")} characters, each synthesized while the one before it plays.`;
        current = { segments };
        launch(segments, 0);
      };

      // Fix for the button that ignored clicks while the voice list loaded: the click
      // works at once, and the list fills in whenever (if ever) it arrives.
      btn.addEventListener("click", () => (active ? stopNarration() : startNarration()));
      this.narrator = { start: startNarration, stop: stopNarration, isActive: () => active };
      btn.narrator = this.narrator;

      const loadVoices = async () => {
        const ctl = typeof AbortController === "function" ? new AbortController() : null;
        const timer = ctl ? setTimeout(() => ctl.abort(), 8000) : null;
        try {
          const vr = await fetch("/speech/voices", ctl ? { signal: ctl.signal } : undefined);
          if (!vr.ok) throw new Error(`voices ${vr.status}`);
          const voices = await vr.json();
          if (!Array.isArray(voices) || voices.length === 0) throw new Error("no voices");
          const chosen = voiceSel.value;
          voiceSel.textContent = "";
          for (const v of voices) {
            const opt = document.createElement("option");
            opt.value = v.short_name;
            opt.textContent = `${v.name || v.short_name}  [${v.engine || "piper"}${v.slow === true ? ", slow" : ""}]`;
            if (v.short_name === chosen) opt.selected = true;
            voiceSel.appendChild(opt);
          }
          voiceList = voices;
          voiceState = "ok";
          updateSlowNotice();
        } catch (_) {
          voiceState = "down";
          placeholder.textContent = "Browser voice (the voice service is not available)";
        } finally {
          if (timer) clearTimeout(timer);
        }
      };
      loadVoices();
    },

    // A LiveView patch puts the server's label back; keep showing that it narrates.
    updated() {
      if (this.narrator && this.narrator.isActive()) this.el.innerText = "⏹ Stop narration";
    },

    destroyed() {
      if (this.narrator) this.narrator.stop();
    },
  };

  // -------- ProgressTracker: mark-complete events → cookie --------
  // Listens for {chapter, session, done} and merges into the suite_progress
  // cookie: URL-encoded JSON {"<chapter>": ["<done session slug>"]}.
  // A browser silently drops a cookie over 4,096 bytes, so it holds nothing
  // else. Older cookies held {"<chapter>": {"<slug>": {"done": true, "at": …}}};
  // they are still read, and are rewritten in the new form on the next mark.
  function readProgressCookie() {
    const m = document.cookie.match(/(?:^|;\s*)suite_progress=([^;]+)/);
    if (!m) return {};
    let raw;
    try { raw = JSON.parse(decodeURIComponent(m[1])); } catch (_) { return {}; }
    const progress = {};
    for (const [chapter, sessions] of Object.entries(raw || {})) {
      if (Array.isArray(sessions)) progress[chapter] = sessions;
      else if (sessions && typeof sessions === "object")
        progress[chapter] = Object.keys(sessions).filter((slug) => sessions[slug]?.done === true);
    }
    return progress;
  }
  function writeProgressCookie(p) {
    const v = encodeURIComponent(JSON.stringify(p));
    document.cookie = `suite_progress=${v}; path=/; max-age=${60 * 60 * 24 * 365}; samesite=lax`;
  }
  window.addEventListener("phx:progress_mark", function (e) {
    if (!e?.detail) return;
    const { chapter, session, done } = e.detail;
    const p = readProgressCookie();
    const others = (p[chapter] || []).filter((slug) => slug !== session);
    p[chapter] = done ? [...others, session] : others;
    writeProgressCookie(p);
  });

  // -------- navigate_external: follow an external URL from LV --------
  window.addEventListener("phx:navigate_external", function (e) {
    if (e?.detail?.url) window.location.href = e.detail.url;
  });

  // Persona chip live-update when the hub path picker fires.
  window.addEventListener("phx:suite_chip_update", function (e) {
    const chip = document.getElementById("persona-chip-nav");
    if (chip && e?.detail?.label) chip.textContent = e.detail.label;
  });

  // Progress clear from /learn/progress.
  window.addEventListener("phx:progress_clear", function () {
    document.cookie = "suite_progress=; path=/; max-age=0; samesite=lax";
  });

  // A pushed `narrate_chapter` event (LearningLive.Chapter) starts that chapter's
  // Narrator, the same as its button: the whole chapter, in segments.
  window.addEventListener("phx:narrate_chapter", function (e) {
    const num = e?.detail?.num;
    if (num === undefined || num === null) return;
    const btn = document.querySelector(`[phx-hook="Narrator"][data-chapter="${Number(num)}"]`);
    if (btn && btn.narrator && !btn.narrator.isActive()) btn.narrator.start();
  });

  // -------- UberHelp open: echo event for the drawer in root layout --------
  window.addEventListener("phx:uber_open", function (e) {
    const drawer = document.getElementById("uber-help-drawer");
    if (!drawer) return;
    // One way to open it, so assistive technology hears about it too.
    QwenDrawer.open();
    if (e?.detail) {
      if (e.detail.seed) {
        drawer.dataset.seed = e.detail.seed;
        // Offer it as the question, ready to send or edit.
        const input = document.getElementById("uber-help-input");
        if (input && !input.value) input.value = e.detail.seed;
      }
      if (e.detail.session) drawer.dataset.session = e.detail.session;
    }
  });

  // -------- QwenDrawer (global init — drawer lives in root layout,
  // outside any LiveView DOM, so we use window events instead of a LV hook).
  //
  // Listens for `phx:qwen:page` (dispatched by Phoenix when the server-side
  // WorkbenchWeb.Qwen.Hook calls push_event "qwen:page") to keep the drawer
  // page-aware. Writes page_type/key/title/route/path/seed into dataset,
  // re-renders the chip row with per-page-type prompts, handles send + in-app
  // link interception (relative hrefs navigate via liveSocket).
  const QwenDrawer = {
    init() {
      this.el = document.getElementById("uber-help-drawer");
      if (!this.el) return;
      if (this._initialized) return;
      this._initialized = true;

      this.fab = document.getElementById("uber-help-fab");
      this.closeBtn = document.getElementById("uber-help-close");
      this.form = document.getElementById("uber-help-form");
      this.input = document.getElementById("uber-help-input");
      this.log = document.getElementById("uber-help-log");
      this.chipsEl = document.getElementById("uber-help-chips");
      this.ctxEl = document.getElementById("uber-help-context");

      // Read the initial page context from <meta name="qwen-page"> if
      // present (controller-rendered pages) so we're not blank before the LV
      // handle_params event fires.
      this.bootstrapFromMeta();

      // Listen for LV-pushed updates.
      window.addEventListener("phx:qwen:page", (e) => this.applyPage(e.detail));

      // Open / close / keyboard.
      this.fab && this.fab.addEventListener("click", () => this.open());
      this.closeBtn && this.closeBtn.addEventListener("click", () => this.close());
      document.addEventListener("keydown", (e) => { if (e.key === "Escape") this.close(); });

      // Submit.
      this.form && this.form.addEventListener("submit", (e) => {
        e.preventDefault();
        const text = (this.input.value || "").trim();
        if (!text) return;
        this.input.value = "";
        this.send(text);
      });

      // In-app link interception: clicks on <a href="/..."> inside the log
      // navigate via liveSocket instead of doing a full reload.
      this.log && this.log.addEventListener("click", (e) => {
        const a = e.target.closest && e.target.closest("a");
        if (!a) return;
        const href = a.getAttribute("href") || "";
        if (href.startsWith("/") && !a.hasAttribute("target") && window.liveSocket) {
          e.preventDefault();
          this.close();
          if (typeof window.liveSocket.historyRedirect === "function") {
            window.liveSocket.historyRedirect(href, "push");
          } else {
            window.location.href = href;
          }
        }
      });

      // Render initial chips from whatever context we have.
      this.renderChipsFromDataset();
      this.renderContextStrip();
    },

    bootstrapFromMeta() {
      try {
        const meta = document.querySelector('meta[name="qwen-page"]');
        if (!meta) return;
        const payload = JSON.parse(meta.getAttribute("content") || "{}");
        this.applyPage(payload);
      } catch (_err) { /* ignore */ }
    },

    applyPage(p) {
      if (!p) return;
      const el = this.el;
      if (p.page_type !== undefined) el.dataset.pageType = p.page_type || "unknown";
      if (p.page_key !== undefined) el.dataset.pageKey = p.page_key || "";
      if (p.session_id !== undefined) el.dataset.sessionId = p.session_id || "";
      if (p.page_title !== undefined) el.dataset.pageTitle = p.page_title || "";
      if (p.route !== undefined) el.dataset.route = p.route || "";
      if (p.path !== undefined) el.dataset.path = p.path || "real";
      if (p.seed !== undefined) el.dataset.seed = p.seed || "";

      if (Array.isArray(p.chips)) {
        this.chips = p.chips;
      }
      this.renderChipsFromDataset();
      this.renderContextStrip();
    },

    renderChipsFromDataset() {
      if (!this.chipsEl) return;
      this.chipsEl.innerHTML = "";
      const chips = this.chips && this.chips.length ? this.chips : this.defaultChips();
      chips.forEach((c) => {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.textContent = c.label;
        btn.dataset.prompt = c.prompt || c.label;
        btn.addEventListener("click", () => this.send(btn.dataset.prompt));
        this.chipsEl.appendChild(btn);
      });
    },

    defaultChips() {
      return [
        { id: "here", label: "Where am I?", prompt: "Where am I, and what's this page for?" },
        { id: "do", label: "What can I do?", prompt: "What can I do on this page?" },
        { id: "walk", label: "Walk me through", prompt: "Walk me through this page as if I just arrived." },
      ];
    },

    renderContextStrip() {
      if (!this.ctxEl) return;
      const type = this.el.dataset.pageType || "unknown";
      const title = this.el.dataset.pageTitle || "";
      const route = this.el.dataset.route || "";
      this.ctxEl.innerHTML =
        `<span class="qwen-ctx-type">${type}</span>` +
        (title ? `<span class="qwen-ctx-title">${this.escape(title)}</span>` : "") +
        (route ? ` <span class="qwen-ctx-route" style="color:#5a6ea0;">${this.escape(route)}</span>` : "");
    },

    escape(s) {
      return window.QwenMarkdown.escape(s);
    },

    open() {
      if (!this.el) return;
      if (!this.el.classList.contains("on")) this.returnFocusTo = document.activeElement;
      this.el.classList.add("on");
      this.el.setAttribute("aria-hidden", "false");
      this.fab && this.fab.setAttribute("aria-expanded", "true");
      setTimeout(() => this.input && this.input.focus(), 50);
    },

    close() {
      if (!this.el || !this.el.classList.contains("on")) return;
      this.el.classList.remove("on");
      this.el.setAttribute("aria-hidden", "true");
      this.fab && this.fab.setAttribute("aria-expanded", "false");
      const back = this.returnFocusTo;
      if (back && back.isConnected) back.focus(); else if (this.fab) this.fab.focus();
    },

    appendMsg(role, text) {
      const el = document.createElement("div");
      el.className = "msg " + role;
      el.textContent = text;
      this.log.appendChild(el);
      this.log.scrollTop = this.log.scrollHeight;
      return el;
    },

    appendMarkdown(role, text) {
      const el = this.appendMsg(role, "");
      el.innerHTML = this.renderMarkdown(text);
      this.log.scrollTop = this.log.scrollHeight;
      return el;
    },

    // Markdown rendering lives in qwen_markdown.js (escapes attributes and
    // allow-lists link targets; issue #44).
    renderMarkdown(s) {
      return window.QwenMarkdown.render(s);
    },

    async send(text) {
      if (!this.log) return;
      this.open();
      this.appendMsg("user", text);
      const pendingEl = this.appendMsg("assistant", "⏳ …");
      const pathCookie = document.cookie.match(/(?:^|;\s*)suite_path=([^;]+)/);
      const cookiePath = pathCookie ? decodeURIComponent(pathCookie[1]) : null;
      const body = {
        user_msg: text,
        page_type: this.el.dataset.pageType || "unknown",
        page_key: this.el.dataset.pageKey || null,
        route: this.el.dataset.route || location.pathname,
        page_title: this.el.dataset.pageTitle || document.title,
        path: cookiePath || this.el.dataset.path || "real",
        seed: this.el.dataset.seed || "",
        session_id: this.el.dataset.sessionId || null,
      };
      try {
        const res = await fetch("/api/uber-help", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(body),
        });
        const j = await res.json();
        if (res.ok && j.reply) {
          pendingEl.innerHTML = this.renderMarkdown(j.reply);
        } else {
          pendingEl.className = "msg error";
          pendingEl.textContent = j.hint || j.error || "Qwen error";
        }
      } catch (_err) {
        pendingEl.className = "msg error";
        pendingEl.textContent = "Network error. Is Qwen running? ./Qwen3.6/scripts/start_qwen.ps1";
      }
    },
  };

  // -------- Suite-wide cookie bridge: the path chosen on the hub also applies to
  // /learninglabs/*.html, without a second picker. --------
  window.addEventListener("phx:suite_set_cookie", function (e) {
    if (!e || !e.detail || !e.detail.name) return;
    document.cookie = e.detail.name + "=" + String(e.detail.value || "") +
      "; path=/; max-age=" + 60 * 60 * 24 * 365 + "; samesite=lax";
  });

  // Media events do not bubble, so these listen in the capture phase. (Inline
  // handlers are blocked by the page's script policy.)
  // A playlist: when one part ends, load and play the next (#35).
  document.addEventListener("ended", function (e) {
    const el = e.target;
    if (!el.dataset || !el.dataset.playlist) return;
    const parts = JSON.parse(el.dataset.playlist);
    const next = (+el.dataset.part || 0) + 1;
    if (next >= parts.length) return;
    el.dataset.part = next;
    el.src = parts[next];
    el.play();
    const track = el.querySelector("track");
    const captions = JSON.parse(el.dataset.captions || "[]")[next];
    if (track && captions) track.src = captions;
    if (track) track.track.mode = captions ? "showing" : "disabled";
    const label = document.getElementById("part-label-" + el.id);
    if (label) label.textContent = "Part " + (next + 1) + " of " + parts.length;
  }, true);

  // A figure that is not there shows its placeholder.
  document.addEventListener("error", function (e) {
    const el = e.target;
    if (!el.matches || !el.matches("img[data-fallback]")) return;
    el.style.display = "none";
    el.nextElementSibling.style.display = "block";
  }, true);

  // -------- Math: typeset the element's LaTeX with KaTeX. The source text stays
  // when KaTeX is unavailable (offline) or cannot parse it. --------
  const MathHook = {
    mounted() {
      const tex = this.el.textContent.trim();
      if (!tex || !window.katex) return;
      try {
        const html = window.katex.renderToString(tex, { displayMode: true, throwOnError: true });
        this.el.innerHTML = html;
        this.el.setAttribute("title", tex);
      } catch (_) { /* keep the source */ }
    },
  };

  // -------- ProgressSync: after live navigation the server still has the
  // progress from when the page connected; send it the current cookie. --------
  const ProgressSync = {
    mounted() { this.pushEvent("progress_sync", { progress: readProgressCookie() }); },
  };

  // -------- Disclosure: keep aria-expanded true to what JS.toggle shows. --------
  const Disclosure = {
    mounted() {
      const target = document.getElementById(this.el.getAttribute("aria-controls"));
      if (!target) return;
      const sync = () =>
        this.el.setAttribute("aria-expanded", String(getComputedStyle(target).display !== "none"));
      sync();
      this.observer = new MutationObserver(sync);
      this.observer.observe(target, { attributes: true, attributeFilter: ["style", "class"] });
    },
    destroyed() { this.observer && this.observer.disconnect(); },
  };

  const hooks = {
    CompositionCanvas: window.CompositionCanvas,
    Math: MathHook,
    ProgressSync: ProgressSync,
    Disclosure: Disclosure,
    PodcastSegment: PodcastSegment,
    Narrator: Narrator,
  };

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => QwenDrawer.init());
  } else {
    QwenDrawer.init();
  }

  const { Socket } = window.Phoenix;
  const { LiveSocket } = window.LiveView;

  const liveSocket = new LiveSocket("/live", Socket, {
    params: { _csrf_token: csrfToken },
    hooks: hooks,
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
})();
