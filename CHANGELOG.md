# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- **A lab that shows an information detour** (`epistemic-cue-before-reward`, maze `cue_t_maze`): the agent reads a sign before choosing an arm. Studio and Run Maze give their agents the same two-context model as the recipe, and a run that ends on the wrong arm says so instead of "goal reached".

### Fixed

- **A new host gets its tutors on the first start.** The seeder uploaded the book chapters before LibreChat's RAG service was listening, every upload failed, and no agents or prompts were created. It now waits for the service (at most 300 seconds, `LC_RAG_WAIT_SECONDS`). If upload still fails, agents, prompts and learner access are created anyway, the launcher says `CHAPTER SEARCH IS MISSING` and why, and `seed.py` exits 1. `verify_suite.py` now checks chapter search.
  - `scripts/RELEASE_RUNBOOK.md` section 2 now sets a local embedding model. LibreChat's example sets none, so the RAG service sent the chapter text to OpenAI, which refused the placeholder key. On a host set up without it, add the two `EMBEDDINGS_` lines to `Qwen3.6/librechat/.env`, recreate `rag_api` and run `tools/librechat_seed/seed.py` again.

- **The stop scripts stop what they say they stop (#48).** `stop_suite.sh` and `stop_suite.ps1` reported success with the containers still running, because Docker Compose refused the command while a required variable was unset. They now check, name what is left and exit 1. `Qwen3.6/scripts/restart_all` could likewise restart nothing. On Alpine (BusyBox `lsof`), `stop_suite.sh` could also kill every process it could see.

- **The Windows launcher no longer hangs or gives up early (#48).** `start_suite.ps1` never got past the voice service's endless `/sse`, stopped before Phoenix when the seeder wrote to stderr, and kept waiting for a model server that had already exited.

- **A clean checkout can start LibreChat and the voice service (#179).** The voice build pointed at a folder that does not exist, and the Compose overlay mounted files that are not in the repository. `librechat.yaml` is now made from `Qwen3.6/librechat.yaml.template` when it is missing, the custom start page is optional, MongoDB's data folder is prepared on Linux (it restarted for ever), and the release runbook names both Compose files and gives the command for new secrets.

- **A failed tick no longer acts (#107).** After `Perceive` or `Plan` failed, the agent still emitted an action based on its previous observation, and `Step` reported no error. Now there is one error, no action, and the world does not move. The Bird Meadow page does not yet show a message when this happens.

- **Learners who already had editor rights lose them (#126).** The next seeding run makes them viewers and gives authors their ownership back. Roles that an admin assigned in LibreChat are kept; a role changed directly in MongoDB may be reset (see `tools/librechat_seed/README.md`).

- **Each app runs its own tests from its own folder (#74).** `agent_plane`, `composition_runtime` and `world_models` could not. A CI job now runs every app's tests on their own.

- **The belief-over-history recipe no longer claims smoothing (#156).** The runtime filters; it sends no backward message. `mix cookbook.validate` now rejects the claim.

- **Course progress keeps all 39 sessions.** The `suite_progress` cookie passed the browser's 4,096-byte limit at the last session, and the save was dropped without an error. It now lists only the finished sessions; progress stored in the old form is still read.

- **Dead links in the guide.** The seven simulator links on `/guide/labs` open the simulators, and the knowledgebase's topic links on `/guide/jido` and its topic pages open the topic pages. The LibreChat lab coaches name the same simulator addresses; run `tools/librechat_seed/seed.py` again to update agents that are already seeded.

- **`ClaudeSpeak/claude-voice-connector-http/start.ps1` runs in Windows PowerShell 5.1.** It did not parse (`??`) and declared a parameter named `$Host`, which PowerShell refuses; that parameter is now `-BindHost`.

- **Agents reach the goal in the maze labs.** Two causes, both in the engine:  
  - A new episode put the world back to its start but the agent still believed it stood on the goal. It walked, and learned, from the wrong tile, so learning agents got slower with every episode. `AgentPlane.Actions.BeginEpisode` now returns the state belief to D and keeps what was learned; it runs on "Run again", on Reset and when Studio attaches an agent. Resetting an attached run answers `{:ok, :learning_kept}` instead of `{:error, :agent_beliefs_kept}`.  
  - Plans that end short of the goal were scored only by what they meet on the way, so an agent whose goal is further off than its horizon wandered. The new **look-ahead** setting (planner blocks, recipes, `/world`; default 0 in the engine) values where a plan ends by the best expected free energy still to come. The beam planner always ranks the starts of plans that way and no longer drops the route; it also scores each step only once.  
  - Limit: look-ahead assumes the state becomes known, so an agent that must first find something out needs plans long enough to do so and use it (`DiscreteTime.cost_to_go/5`).

- **Recipes run what they describe.** Beliefs that are said to sharpen start broad, the waypoint and set-point recipes set the preferences they talk about (new `preferences` runtime key), and claims that the mazes cannot show were replaced by measured ones.

- **`scripts/stop_suite.ps1` no longer stops unrelated Elixir work.** It force-stopped every `beam`, `erl`, `werl` and `epmd` process on the machine. That sweep is now opt-in with **`-SweepBeam`** (the counterpart of `stop_suite.sh --sweep-beam`); a normal run stops the recorded pid trees and whatever listens on the suite's ports.

- **Windows suite scripts (`scripts/start_suite.ps1`, `scripts/stop_suite.ps1`)**  
  - UTF-8 BOM and parser-safe strings so Windows PowerShell loads the scripts correctly.  
  - `stop_suite.ps1`: stopped using `$pid` as a variable (conflicts with the read-only `$PID` automatic variable); stopped `llama-server` via `Qwen3.6/.qwen_pid`; process-tree kill via `taskkill /F /T`; port cleanup with `netstat` fallback; Docker `stop` / `down` ordering; no conflicting `Start-Process -WindowStyle` + `-NoNewWindow`.  
  - `start_suite.ps1`: health-check progress; Docker Compose exit handling; `mix` preflight for Phoenix; clearer error log tails; `UID`/`GID` defaults for Compose on Windows; Qwen/Phoenix helper `Start-Process` hardening; **`Invoke-WebRequest` no longer leaves the “Reading web response” progress UI** (`$ProgressPreference` scoped in `Test-Http`).  
  - **`docker compose up`** run through **`cmd /c` … `2>&1`** so PowerShell 7 does not treat Compose stderr as a terminating error under `$ErrorActionPreference = Stop`.  
  - On success, **opens the Phoenix workbench in the default browser** (use **`-NoBrowser`** to skip, e.g. CI).

- **Qwen local server (`Qwen3.6/scripts/start_qwen.ps1`)**  
  - Port checks use **`.NET IPGlobalProperties`** instead of `Get-NetTCPConnection` where NetTCPIP is unavailable or flaky.

- **LibreChat Docker (tracked overlay `Qwen3.6/compose.librechat-workshop.yml`)**  
  - `start_suite` / `stop_suite` (PowerShell and bash) merge **`docker-compose.yml`** with this file so workshop settings are versioned while **`Qwen3.6/librechat/`** stays gitignored for local DB, `.env`, and uploads.  
  - **MongoDB**: **`999:999`** (official `mongo:8` user) for `./data-node` on Docker Desktop.  
  - **Meilisearch**: **`MEILI_HTTP_ADDR`**, **`0:0`** on bind mounts (fixes permission denied / crash loops on Windows).  
  - **LibreChat API**: **`0:0`** so **`./logs`** / **`./uploads`** bind mounts are writable (`EACCES` on `error-*.log`).  
  - **Voice service**: build **`context: ../ClaudeSpeak`** relative to the tracked compose file.

- **Upstream LibreChat base (`Qwen3.6/librechat/docker-compose.yml`, when present locally)**  
  - **Meilisearch**: removed erroneous **`MEILI_HOST`** from the Meilisearch service (that URL belongs on the API only).

### Changed

- **Agents stop at the first failed action (#107).** `ActiveInferenceAgent` uses a new strategy, `AgentPlane.HaltOnError`. `Act` acts once per observation, so a second `Act` without a new `Perceive` is an error. `AgentPlane.Runtime` returns `{:error, error}` for a failed action, where it returned `:ok`.
- **Bird Meadow: ConvergentBird can prefer approach.** It now models where its partner is (direction and distance) and sings only the song it prefers; the direction-only version is `Meadow.convergent_bearing/1`. After hearing its song from 2 to 4 tiles away, stepping toward it is its most probable single action.
- **Bird Meadow: the result, and a correction.** With a shared song, two birds stayed slightly closer: 4.6 tiles apart on average, against 5.1 with different songs and 5.1 moving at random (200 runs of 120 ticks, rules fixed before the run). The gain is about half a tile, not a full one. A first run of 30 measured about the same gaps but was too small to pass. The earlier 5.27 / 5.2 tile comparison of same and different songs could not have found a difference, because every bird sang all four songs equally often. Design, review and figures: `active_inference/docs/decisions/bird-meadow-approach.md`.
- **Bird Meadow: Reset waits for a slow step.** Pressing Reset while a step took more than 5 seconds crashed the page. It now waits up to 60 seconds, as the page's other reads do.

- **`.gitignore`**: extend media ignore patterns for shorts tooling (unchanged policy: whole **`Qwen3.6/librechat/`** directory remains ignored except what upstream nested `.gitignore` already excludes).
