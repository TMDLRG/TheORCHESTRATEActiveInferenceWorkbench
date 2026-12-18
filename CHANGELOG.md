# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- **Bird Meadow: Complex and Resonant birds that respond to the song** (#14). Both tiers were rebuilt and are back on the page: Complex on the 8x8 meadow, Resonant on the 4x4. A Complex bird is a Convergent bird that also models whether its partner sings the song it prefers. A Resonant bird also holds one fixed belief about when a partner sings. Rules, thresholds and the page's sentences were fixed and pushed before the run (`docs/decisions/bird-meadow-complex-resonant.md`); every gate passed. Complex birds with a shared song stayed 0.43 tiles closer than with different songs (200 runs of 120 ticks), which is less than a full tile. Resonant birds sang right after hearing the song they prefer 49% of the time, against 17% after silence (60 runs of 60 ticks); birds built without the belief, with a different song, or with no preferred song did not, or did so far less. The Resonant belief is given, not learned, and it is not accurate; the page says so. The earlier models stay in the code as `Meadow.complex_position/1` and `Meadow.resonant_swap/1`.
- **The L5 example runs two levels** (`active_inference/docs/decisions/l5-two-level-model.md`). It is one agent whose model has two levels: an upper level over regions of the maze predicts which region comes next, and the tile level takes that prediction as its preference for the region it will see next. Until now Labs and Studio ran L5 as one flat agent that looked 30 moves ahead. **Saved copies of the L5 example now run two levels too**: any spec whose upper block (`meta_agent`) is wired into its lower block's `preference` port compiles to the two-level model, and its stored `lookahead` is ignored. Learners, other planners, a custom A, B or C, a spread-out start and the cue maze are refused with a sentence that says why. The maze can report the region the agent stands in (a new optional observation channel, `:region`). `WorldModels.Spec.TwoLevelRelease` is the one place that switches this on or off. **Measured on 18 December 2026**, one run with its gates set beforehand, all three passed: on the 11×11 maze, within 60 moves, plans of 3 moves reached the goal in 200 of 200 runs with the upper level, in 1 of 60 with it switched off, and in 2 of 60 when it named a random next region. **It is not better than the flat agent at reaching the goal**: a flat agent that looks 30 moves ahead reached it in 100 of 100 runs too, and in fewer moves (median 16 against 21). What the two-level agent shows is that the tile level needs no deep look-ahead when the region level sets its next preference. The region map is given, not learned. Gates, figures, limits and the evidence files are in section 8.5 of that document.

- **A lab that shows an information detour** (`epistemic-cue-before-reward`, maze `cue_t_maze`): the agent reads a sign before choosing an arm. Studio and Run Maze give their agents the same two-context model as the recipe, and a run that ends on the wrong arm says so instead of "goal reached".

### Removed

- **The sector library** (`AgentPlane.SectorModel`, `AgentPlane.Hierarchical.select_sector/2`, the `:sectors` and `:subgoals` options of `Hierarchical.new/1`, `WorldPlane.Worlds.sectors_for/1`). Nothing but tests used it, and choosing a sector rewrote the agent's likelihood A instead of its preferences (#65). `Hierarchical.new/1`, `switch_context/2` and `tick/1` stay; passing `:sectors` raises and names the replacement.

### Fixed

- **The Builder no longer draws one block over another when port labels are long.** In the L5 example the lower block covered the upper block's output port and the wire between the two levels. A block with port labels is now sized to the measured width of its labels, a block that would cover another is moved down when a spec is opened, and the seeded L5 example has a stacked layout. Saved positions change only when you move or edit something.
- **The L5 example's page offers a run only in the mazes it compiles for.** It listed the cue maze, where the two-level model is refused; it now leaves that maze out and says why.
- **`SwapContext` no longer crashes on a ConvergentBird** (#14). Its result was merged into the agent's state, and the merge read the bird's list of offset pairs as a keyword list (`ArgumentError`). The action now sets C through a state operation; the bundle is otherwise untouched.

- **The free-energy score is now reported with an exact bound next to it** (#50). The engine keeps its floored logarithms (the SPM convention) for F, so F could sit far below -ln p(o): a prior of 1e-300 scored 36.84 where the bound is 690.78. `choose_action` now also returns `f_exact`, computed with exact logarithms; it is reported only and never scores a policy. The pages label F "F (floored)". A habit prior smaller than 1e-16 is now used as given (`DiscreteTime.log_habit/1`), and the KL action returns `:infinity` for distributions with disjoint support.

- **Plan no longer re-infers what Perceive already inferred** (#146). On the mean-field path Plan swept the beliefs again with a limit of 4 passes, so its beliefs differed from Perceive's in every one of 400 test models. The limit is now 64 passes; Perceive records whether its sweep converged, and Plan reuses those beliefs when nothing changed. A sweep that stops at the limit is flagged `converged?: false`. The default exact path is unchanged.

- **The continuous filter weighs the measured rate by its own precision** (#58). The velocity estimate settled at half the measured rate whatever `pi_f` was, and it flipped sign forever at `pi_f` 40, 120 and 200. `AgentPlane.Skills.GeneralizedFilter` now has a precision `pi_s1` for the rate (default `pi_s * dt^2 / 2`, the noise of a one-step difference; pass `pi_s1: pi_s` if the noise is smooth), takes enough sub-steps to stay stable, and refuses a step that needs more than 10,000 with a `Jido.Error.ValidationError`. Every number in the three `continuous-*` recipes changed; at the default the velocity estimate stays near 0.

- **Bird Meadow's Complex and Resonant birds run about five times faster** (#141). Each Jido action ran in its own task, which copied the agent's state (138 MB on an 8x8 meadow) both ways. `AgentPlane.HaltOnError` now runs actions in the agent's process: one bird's tick went from about 8.7 s to 1.8 s.

- **Bird Meadow, Birdsong and the cue task refuse models too large to run** (#91), before building them, as the maze builder already did.

- **Event-log entries survive a crash of the writer** (#72). Entries waited in the writer's memory and were lost when it stopped. They now wait in an ETS table owned by `WorldModels.EventLog.Buffer` until Mnesia has them, and `flush` reports entries dropped at the queue limit as `{:error, {:dropped, n}}`.

- **Dependencies with security advisories** (#104): `mint` 1.12.1 and `phoenix_live_view` 1.2.18. `mix hex.audit` passes, and CI no longer ignores its result.

- **`mix q` passes again and runs in CI** (#78). Six compiler warnings in test files stopped it. CI now runs `mix q` and `mix cookbook.validate`. A new `.gitattributes` keeps Elixir sources at LF, so the format check also passes in a Windows checkout. On Elixir 1.18 with OTP 28 the build stopped at regexes kept in module attributes (`cookbook/loader.ex`, `markdown_helper.ex`); they are now functions, and a test fails on any module attribute that holds a regex.

- **The release gate checks every 12-word window** (#118). It kept one window in four and caught about a quarter of a copied passage; it now catches all of it. It also fails on licence wording that contradicts NOTICE (#319); README, BRANDING, Credits and the local guides now use NOTICE's terms. Whether the book material may be used this way is recorded as an open question in `BOOK_SOURCES.md`.

- **Printed page numbers no longer appear in the book extracts** (#34): 11 (chapter 1), 23 (chapter 2) and 181 (chapter 9).

- **The eight concept-building modules are linked from `/guide/labs`** (#47) and are served from a fresh checkout.

- **The predictive-coding recipes say which prior mode they use** (#59, new `runtime.pc_prior`), and the frog-pond recipes model the cue at the world's 75% reliability (#66).

- **Documentation that disagreed with the code** (#26, #117): curriculum and equation counts, the voice service's setup, Mnesia tables, ports, the capture checklist's session address, and three tests that used `Process.sleep`.

- **The Meadow comparison tests say what they test** (#178). The v2 experiment and experiment two are labelled informational; the bound that passed when the random walk did better is gone.

- **Scripts run from any folder** (#77): the shorts slide script, the upload and planning notes, the Qwen runbook and the stdio voice connector's `.mcp.json`.

- **The Qwen smoke test checks all five endpoints and fails on any** (#80); `stop_qwen.ps1` stops only its own server unless `-All` is given, and neither it nor `stop_suite.ps1` ends another program that Windows has given a recorded process number. The launcher reports a part that failed to start under "NOT running" (#180).

- **The stdio voice connector's transcript page always needs its token** (#129). With `VOICE_UI_TOKEN` unset, any local program could read the transcripts and audio. A token is now generated once and kept in `<data dir>/ui_token` with owner-only permissions; `--url` prints a sign-in link and `--open` opens it. The HTTP service's `speak_status` now estimates the time left from the engine that runs the job (#81); it used Piper's estimate for XTTS jobs.

- **Bird Meadow offers only the tiers whose preferred song matters** (#14). In the Complex and Resonant models nothing a bird does changes what it expects to hear, so the preferred song made no difference to what they did; the page stopped offering those models (they stay in the code under new names; the rebuilt tiers are under Added). Simple, Complex and Resonant birds now have 6 actions, with one song of their own instead of all four. Simple birds hold still less often (0.60 to 0.37 at the first step in silence), so seeded Simple runs differ from earlier ones. Convergent birds are unchanged.

- **The L5 hierarchical example says what runs** (#65). Labs and Studio run its lower level as one agent; the meta level is a design that is drawn but not executed. The three knobs that changed nothing (`sector_count`, `macro_horizon`, `micro_horizon`) are gone; a saved spec that still has them loads and compiles to the same model. The `preference` wire from meta to sub is labelled "drawn, not executed" on the canvas, in the Builder's lists and on `/guide/blocks`.

- **A new host gets its tutors on the first start.** The seeder uploaded the book chapters before LibreChat's RAG service was listening, every upload failed, and no agents or prompts were created. It now waits for the service (at most 300 seconds, `LC_RAG_WAIT_SECONDS`). If upload still fails, agents, prompts and learner access are created anyway, the launcher says `CHAPTER SEARCH IS MISSING` and why, and `seed.py` exits 1. `verify_suite.py` now checks chapter search.
  - `scripts/RELEASE_RUNBOOK.md` section 2 now sets a local embedding model. LibreChat's example sets none, so the RAG service sent the chapter text to OpenAI, which refused the placeholder key. On a host set up without it, add the two `EMBEDDINGS_` lines to `Qwen3.6/librechat/.env`, recreate `rag_api` and run `tools/librechat_seed/seed.py` again.

- **Course progress keeps all 39 sessions.** The `suite_progress` cookie passed the browser's 4,096-byte limit at the last session, and the save was dropped without an error. It now lists only the finished sessions; progress stored in the old form is still read.

- **Dead links in the guide.** The seven simulator links on `/guide/labs` open the simulators, and the knowledgebase's topic links on `/guide/jido` and its topic pages open the topic pages. The LibreChat lab coaches name the same simulator addresses; run `tools/librechat_seed/seed.py` again to update agents that are already seeded.

- **`ClaudeSpeak/claude-voice-connector-http/start.ps1` runs in Windows PowerShell 5.1.** It did not parse (`??`) and declared a parameter named `$Host`, which PowerShell refuses; that parameter is now `-BindHost`.

- **A failed tick no longer acts** (#107). When `Perceive` or `Plan` failed, the agent still acted on its previous observation, and `Step` reported nothing. `AgentPlane.HaltOnError` now stops at the first failure, `AgentPlane.Runtime` returns the error instead of `:ok`, `Act` works once per observation (a second `Act` without a new `Perceive` is an error), and the maze, birdsong and Bird Meadow runners leave the world as it was. The birdsong and Bird Meadow pages say what went wrong, and Bird Meadow pauses the run.

- **Learners may use shared agents, not edit them** (#126). Learners who had got the editor role from an older `tools/librechat_seed/globalize.py` kept it. The next run sets them to viewer and gives authors their ownership back. Roles that an admin assigned in LibreChat are kept; see "What learners may do" in `tools/librechat_seed/README.md`.

- **The stop scripts stop the suite, or say what still runs** (#48). `stop_suite` reported success while Docker Compose had refused and the containers were still up. It now exits 1 and names what is left. `restart_all` had the same fault. The Windows launcher no longer hangs on the voice service's `/sse`.

- **LibreChat and the voice service start from a clean checkout** (#179). The overlay's build folder was wrong, and it needed two files that are not in the repository. The launchers now create `librechat.yaml` from `Qwen3.6/librechat.yaml.template`, and `scripts/RELEASE_RUNBOOK.md` has commands that work on an empty host.

- **Every umbrella app runs its own tests from its own folder** (#74); CI checks it.

- **`perception-belief-over-history` no longer claims smoothing** (#156). The agent filters. `mix cookbook.validate` rejects the claim.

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
  - **Voice service**: build **`context: ../../ClaudeSpeak`**, relative to `Qwen3.6/librechat/` (the folder of the first Compose file).

- **Upstream LibreChat base (`Qwen3.6/librechat/docker-compose.yml`, when present locally)**  
  - **Meilisearch**: removed erroneous **`MEILI_HOST`** from the Meilisearch service (that URL belongs on the API only).

### Changed

- **Bird Meadow: ConvergentBird can prefer approach.** It now models where its partner is (direction and distance) and sings only the song it prefers; the direction-only version is `Meadow.convergent_bearing/1`. After hearing its song from 2 to 4 tiles away, stepping toward it is its most probable single action.
- **Bird Meadow: the result, and a correction.** With a shared song, two birds stayed slightly closer: 4.6 tiles apart on average, against 5.1 with different songs and 5.1 moving at random (200 runs of 120 ticks, rules fixed before the run). The gain is about half a tile, not a full one. A first run of 30 measured about the same gaps but was too small to pass. The earlier 5.27 / 5.2 tile comparison of same and different songs could not have found a difference, because every bird sang all four songs equally often. Design, review and figures: `active_inference/docs/decisions/bird-meadow-approach.md`.
- **Bird Meadow: Reset waits for a slow step.** Pressing Reset while a step took more than 5 seconds crashed the page. It now waits up to 60 seconds, as the page's other reads do.

- **`.gitignore`**: extend media ignore patterns for shorts tooling (unchanged policy: whole **`Qwen3.6/librechat/`** directory remains ignored except what upstream nested `.gitignore` already excludes).
