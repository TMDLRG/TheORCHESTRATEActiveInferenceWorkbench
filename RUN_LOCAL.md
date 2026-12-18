# Active Inference Masterclass — Run Local

One script spins up every service the suite needs.  No barriers — if something fails, the UI degrades gracefully and tells you the exact command to fix it.

## Quick start

```bash
# from repo root
./scripts/start_suite.sh      # macOS / Linux / Git-Bash
./scripts/start_suite.ps1     # Windows PowerShell
```

The launcher boots four services in order, with a readiness check between each:

| Step | Service | Port | Health URL |
|------|---------|------|------------|
| 1/4 | **Qwen 3.6** (llama.cpp) | 8090 | `http://127.0.0.1:8090/v1/models` |
| 2a/4 | **Speech HTTP TTS** (browser narration) | 7712 | `http://127.0.0.1:7712/healthz` |
| 2b/4 | **Speech MCP** (SSE transport for LibreChat) | 7711 | `http://127.0.0.1:7711/sse` |
| 3/4 | **LibreChat Docker stack** (+ MongoDB, pgvector, Meilisearch, rag_api) | 3080 | `http://127.0.0.1:3080/` |
| 4/4 | **Phoenix Workbench** | 4000 | `http://127.0.0.1:4000/` |

When everything is live, the launcher prints the list below. A part that does not start (Qwen, the LibreChat stack, the voice service) is reported with the reason and the log to read; the launcher still starts Phoenix and lists that part under "NOT running" instead (#180). If LibreChat is already up but the voice service is not, it brings the voice service up again.

```
=================================================
 Active Inference Masterclass is live.
=================================================
  Learn hub         : http://127.0.0.1:4000/learn
  Workbench         : http://127.0.0.1:4000/
  Full chat         : http://127.0.0.1:3080/
  Qwen API          : http://127.0.0.1:8090/v1/models
  Speech TTS (HTTP) : http://127.0.0.1:7712/healthz
  Speech MCP (SSE)  : http://127.0.0.1:7711/sse

  Logs              : scripts/.suite/logs/
  Stop              : ./scripts/stop_suite.sh
```

## Stop

```bash
./scripts/stop_suite.sh
./scripts/stop_suite.ps1
```

Stop ends only what the suite started (recorded pids and the suite's ports). If a stalled BEAM that never opened `:4000` is still holding Mnesia locks, add `--sweep-beam` (`.sh`) or `-SweepBeam` (`.ps1`). This kills **every** BEAM / `epmd` process on the machine, including unrelated Elixir work.

## What each service does

### Qwen 3.6 — `Qwen3.6/`
Local 36 GB model served by `llama.cpp`'s OpenAI-compatible API on port 8090.  Used by:
- The embedded **Ask Qwen** uber-help drawer (bottom-right on every page).
- **LibreChat** as the default endpoint (`Qwen 3.6 · Direct` and `Qwen 3.6 · Reasoning`).

Cold start: first boot loads the Q8 weights (~2 minutes).  Subsequent starts are instant because the launcher notices Qwen is already up.

### Speech HTTP TTS — `ClaudeSpeak/claude-voice-connector-http/server.py`
FastAPI wrapper over Piper TTS.  `POST /speak → audio/wav` bytes for a short text, and a job API (`/voice/submit`, `/voice/status/{id}`, `/voice/play/{id}.wav`, `/voice/stop/{id}`) for long ones.  The **Narrator** buttons ("Narrate this session", "Narrate this chapter") read the whole text through the job API: segments of at most 1,000 characters cut at sentence and paragraph ends, the next synthesized while the current one plays, with "Segment n of m" on the page.  The service loads its default voice when it starts (`/healthz` reports `warmup`; `VOICE_WARMUP=0` turns it off), so the first sentence does not wait for the model.  Falls back to the browser's Web Speech API, for the whole text, if offline.

**How fast is a voice (measured 18 December 2026, one machine: CPU only, heavily loaded; no GPU was tried, so nothing here says what a GPU does).** A Piper voice made a 964-character segment (57.8 s of speech) in 3.12 s, about 20 times faster than it plays. XTTS-v2 made a 997-character segment (67.5 s of speech) in 609.5 s, 9.0 times *slower* than it plays; a warm short sentence took 17.3 to 19.3 s for 4.7 to 5.8 s of speech, and the first sentence after a start 263 s, the model load included. So **chapters read well with a Piper voice; XTTS suits a short phrase you can wait for.** A chapter narrated with XTTS leaves minutes of silence between segments, and the page says so:

- The service times every finished job and keeps, per voice, the median of the last five of synthesis time divided by speech time (the first job after a start, which loads the model, is not counted). `GET /voices` (and the MCP `list_voices`) report it as `realtime_factor` (`null` until the voice has been timed), `expected_realtime_factor` (that, or the default for its engine: XTTS on CPU 9.0, Piper 0.06, the numbers above) and `slow` (true when the expected factor is above 0.8: the voice cannot keep up with playback).
- A job's time estimate (`estimated_ms`, `speak_status.remaining_ms`, `/voice/status`) is made from that factor, plus the model load for the first job of an engine. It used to be a flat guess: 199 s for the XTTS segment that took 609.5 s.
- The Narrator page shows, before it reads with a `slow` voice, "This voice is slower than real time on this machine (about 9x): there will be pauses between segments. A faster voice (Jenny (Piper)) reads a chapter without gaps." with a button that switches to that voice and carries on from the segment it was at. When the next segment is not ready as the current one ends, it shows "Waiting for the voice (segment n of m, about T s to go)" with the service's own estimate, not silence.
- `POST /speak` waits twice the job's estimate plus 30 s, never less than `VOICE_SPEAK_TIMEOUT_MIN_S` (default 150) nor more than `VOICE_SPEAK_TIMEOUT_MAX_S` (default 1800) seconds. It used to wait 300 s for XTTS whatever the text. A request that runs out of time gets `504` with the limit, the estimate and what to do (a faster voice, a shorter text, a higher `VOICE_SPEAK_TIMEOUT_MAX_S`); set both variables in the environment of the voice service (the suite's compose file passes them through). The page's own `POST /speech/speak` request waits 30 s and then answers `504` in the same plain way; text that needs longer goes through the job API (`/speech/submit`), which the Narrator uses.

### Speech MCP (SSE) — `ClaudeSpeak/claude-voice-connector-http/mcp_sse_server.py`
Pure ASGI MCP server exposing `speak`, `stop_speaking`, and `list_voices` over SSE at `/sse`.  LibreChat (running inside Docker) reaches it as the `voice` service of `Qwen3.6/compose.librechat-workshop.yml`, at `http://voice:7711/sse`.  Registered in `librechat.yaml` (from `Qwen3.6/librechat.yaml.template`) under `mcpServers.voice`.

### LibreChat — `Qwen3.6/librechat/`
Docker Compose stack: LibreChat Express app + MongoDB + pgvector + Meilisearch + rag_api.  Connected to Qwen as a custom OpenAI-compatible endpoint.  `Qwen3.6/librechat.yaml.template` registers one MCP server, `voice`; `Qwen3.6/RUNBOOK.md` records that LibreChat refuses the `orchestrate` server (`invalid_union`).  On 18 December 2026 the whole stack was run once on one machine: the tutors answered through the local Qwen, a tutor called the voice tool, and the chat bridge opened the right tutor (see `docs/OBSERVED_RUNS_2026-12-18.md` for what was seen and what had to be fixed first).  The seeding scripts have tests (`tools/librechat_seed/tests/`).  The chat tutors need Docker and a model; a first answer can take over a minute on a CPU-bound machine.

### Phoenix Workbench — `active_inference/apps/workbench_web/`
The learning-suite Phoenix app.  Hosts the curriculum (a preface and 10 chapters, 39 sessions), 7 Learning Labs, progress tracker, and the embedded Qwen uber-help drawer.

## Suite URLs

| Surface | URL | Notes |
|---------|-----|-------|
| **Learn hub** | `/learn` | 11-chapter grid + path picker + Labs index |
| **Chapter page** | `/learn/chapter/:num` | Session list + full-chapter podcast + narrate button |
| **Session page** | `/learn/session/:num/:slug` | Path-specific narration, excerpt, figures, podcast segment, labs, Workbench, concepts, quiz, Qwen button |
| **Chat bridge** | `/learn/chat-bridge/session/:num/:slug` | Builds a rich starter prompt and opens LibreChat in a new tab with `?prompt=` pre-filled |
| **Progress** | `/learn/progress` | Heatmap of completed sessions |
| **Learning Labs** | `/learninglabs/:file.html?path=…&beat=…` | 7 standalone sim labs with path + beat URL params honored by the Shell |
| **Chat proxy** | `/chat` | Bounces to LibreChat in a new tab and returns you to `/learn` |
| **Speech** | `/speech/voices`, `/speech/speak`, `/speech/submit`, `/speech/audio/:job_id`, `/speech/stop/:job_id` (all POST but voices) | Reverse-proxies the HTTP TTS and adds its token; graceful 503 when offline |
| **Uber-help** | `/api/uber-help` (POST) | Context-aware tutor; includes session excerpt + glossary + chapter metadata in every request |
| **Workbench** | `/`, `/equations`, `/models`, `/world`, `/builder/new`, `/guide`, `/glass`, `/labs` | Existing Jido-agent IDE surfaces |

## Graceful degradation

The launcher is tolerant — if a service isn't available, the UI still works:

- **Qwen offline** → uber-help drawer shows a “Start Qwen: …” message.
- **Qwen slow** → the drawer waits 45 s for an answer by default, then says Qwen is running but did not answer in time. On this project's development machine (CPU-bound, 3.5 to 7 tokens a second) the first question of a session took 22 to 46 s, because Qwen reads the page's context first. Set `UBER_HELP_TIMEOUT_MS` (5000 to 300000) to wait longer.
- **Speech HTTP offline** → Narrator reads the whole text with the browser Web Speech API, in short utterances, and says so.
- **Voice slower than real time** (XTTS on a CPU) → Narrator says so before it reads, offers the fastest voice in one click, and shows "Waiting for the voice (segment n of m, about T s to go)" between segments instead of silence.
- **Speech MCP offline** → LibreChat shows `voice` as disconnected; voice tools unavailable in the chat.
- **LibreChat offline** → Full-chat link opens `localhost:3080` in a new tab, and the browser shows its own connection error. There is no styled offline page.
- **LibreChat without Docker** → launcher prints a yellow warning and continues.

## First-run setup (one-time)

1. Clone the repo and the sub-repos at `Qwen3.6/` and `ClaudeSpeak/`.
2. Install the Qwen model weights per `Qwen3.6/README.md`.
3. Optional, only to run the voice service without Docker (the suite runs it in the `voice` container) or to use the stdio connector from a local MCP client:
   ```bash
   cd ClaudeSpeak/claude-voice-connector-stdio
   python -m venv .venv
   # macOS/Linux: .venv/bin/python      Windows: .venv\Scripts\python.exe
   .venv/bin/python -m pip install -e .
   .venv/bin/python -m pip install -r ../claude-voice-connector-http/requirements.txt   # mcp>=1.9,<2
   ```
4. Build the Phoenix deps:
   ```bash
   cd active_inference
   mix deps.get
   mix compile
   mix workbench_web.sync_labs
   mix workbench_web.sync_audio
   mix workbench_web.chunk_book
   python apps/workbench_web/priv/book/extract_figures.py
   ```
5. Start Docker Desktop (for LibreChat).
6. `./scripts/start_suite.sh`.

## Updating content

- Edit a session's narration: `active_inference/apps/workbench_web/lib/workbench_web/book/sessions.ex`, then `mix compile` (Phoenix hot-reloads in dev).
- Edit a lab: `learninglabs/*.html`, then `mix workbench_web.sync_labs` copies it into `priv/static/learninglabs/`.
- Add/update a figure: `python apps/workbench_web/priv/book/extract_figures.py` rebuilds every PNG.
- Refresh book chunks (after supplying `book_9780262369978 (1).txt` per [BOOK_SOURCES.md](BOOK_SOURCES.md)): `mix workbench_web.chunk_book`.
- **Cookbook recipes** — author JSON under `active_inference/apps/workbench_web/priv/cookbook/*.json` per [the schema](active_inference/apps/workbench_web/priv/cookbook/_schema.yaml); validate with `mix cookbook.validate`.
- **LibreChat prompts** — ORCHESTRATE-shaped YAML in `tools/librechat_seed/`; re-seed a running LibreChat with `python tools/librechat_seed/seed.py` (see [PROMPT_DESIGN.md](tools/librechat_seed/PROMPT_DESIGN.md)).
- **Screenshots** — capture checklist in [scripts/capture_screenshots.md](scripts/capture_screenshots.md); output under `priv/static/guide/screenshots/`.

## New URLs after the ORCHESTRATE uplift

| Route | Purpose |
|---|---|
| `/guide/creator` | About Michael Polzin (ORCHESTRATE + Level Up author) |
| `/guide/orchestrate` | Primer on the 11-letter framework |
| `/guide/level-up` | Primer on the AI-UMM 6-level model |
| `/guide/features` | Honest state (works / partial / scaffold) for every feature |
| `/guide/learning` | Learning flow guide (paths, chapters, sessions, quizzes, progress) |
| `/guide/workbench` | Workbench surfaces guide (builder, world, labs, glass, equations, models) |
| `/guide/labs` | 7 learning labs with launch params + coach agents |
| `/guide/voice` | Piper / XTTS-v2 / narrator / autoplay shim |
| `/guide/chat` | LibreChat integration, all 27 agents |
| `/guide/jido` | Jido primer + curated knowledgebase (26 topics) |
| `/guide/jido/:topic` | Any knowledgebase/jido/NN-*.md rendered in-place |
| `/guide/jido/docs` | Upstream `jido/guides/*.md` rendered in-place |
| `/guide/credits` | Consolidated credits and attributions |
| `/guide/cookbook` | How to read a recipe card |
| `/cookbook` | 51 Active Inference recipes |
| `/cookbook/:slug` | Recipe detail + Run in Builder + Run in Labs + Run in Studio |
| `/studio` | **Studio dashboard** -- live/stopped/archived agents + trash count |
| `/studio/new` | New run picker: Attach existing / Instantiate from spec / Build from recipe |
| `/studio/run/:session_id` | Live attached-episode view (Detach or Stop agent controls) |
| `/studio/agents/:agent_id` | Per-agent lifecycle panel: Stop / Archive / Trash / Restore / Restart |
| `/studio/trash` | Trashed agents -- Restore / Permanent delete / Empty trash (confirm-guarded) |
| `/guide/studio` | How-to: Studio vs. Labs, the 3-flow picker, lifecycle model |

## Studio vs. Labs

- **`/labs`** is the stable "fresh agent + fresh world per click" runner.  Unchanged.
- **`/studio`** is the flexible workshop: attach an existing agent, manage its lifecycle, soft-delete to trash, restore, empty trash.  Forward-compatible with the future custom-world builder via the `WorldPlane.WorldBehaviour` contract.
- Both paths run real native Jido on the BEAM; the agent is a real `Jido.AgentServer` in each case.  See [STUDIO_PLAN.md](STUDIO_PLAN.md) for the full design.

## Production-ready checklist

- [x] Every route returns 200 under normal conditions (37/37 swept).
- [x] Every chat link opens in a new tab; current tab is never navigated away.
- [x] Uber-help injects the on-page book excerpt + glossary + chapter context.
- [x] LibreChat "Full chat" link pre-fills the conversation input with the session's starter prompt via `?prompt=…`.
- [x] Speech MCP reachable from inside Docker via SSE.
- [x] Graceful degradation documented above for every backend outage.
- [x] Launcher is idempotent (safe to run twice).
- [x] Stop script leaves no orphan processes or Docker containers.
- [x] Progress cookie survives navigation + is correctly URL-decoded.
- [x] Lab deep-links honor `?path=…&beat=…` query parameters.
