# OPS — The ORCHESTRATE Active Inference Workbench

Operational reality of the workbench: deployment, capability ceilings, known failure modes, and the Nx-port roadmap. Read this before claiming the workbench works in your environment, and before claiming it doesn't.

---

## 1. What this workbench is, scoped honestly

This is a **pedagogical Elixir reference implementation** of discrete-time POMDP active inference (Parr, Pezzulo & Friston 2022). It runs on the BEAM with pure-Elixir list-based math. It is **not** a production-scale inference engine — for that, see §4 (Nx port roadmap).

What works at the current scale:
- Single-agent maze episodes with policy depth ≤ 3.
- Multi-agent Bird Meadow with **ConvergentBird at policy depth 1** (the bird tier introduced specifically to fit within the per-action timeout Jido applied until #141 — see §3).
- The audit-anchor tests: two (`vfe_bound`, `elbo_bound`) check bounds against a brute-force forward algorithm; the other three are a source scan, a replay/contract test and a textual lint.
- The full LiveView UI at `/labs/meadow` for interactive demonstration.

What does **not** work at the current scale:
- The earlier ComplexBird (`complex_position/1`) at policy depth ≥ 2 on the meadow's 1000-dim observation space was slow: about 26 s a tick at depth 2 on the 4×4 meadow, measured with 81 policies before #141. On 18 December 2026, with the 36 policies it has had since #14, the same tick took 0.93 s, and 1.7-2.3 s on a machine at full load (see 4.5); deeper policies (depth 3 and more) and depth 2 on the 8×8 meadow have not been re-measured. Until #141 each action ran under Jido's per-attempt timeout (30 s default; ~60 s observed because a timed-out attempt is retried once); agent actions now run in the calling process without a per-action timeout (see 4.5), so a slow step finishes unless the caller stops waiting. The integration test passes at depth 1; the call-response hypothesis at depth 2 is documented as unsolved without an Nx-backed math path. It also cannot be tested with that model: the earlier Complex and Resonant birds ignore the preferred song, whatever the depth, and the Meadow page no longer offers them (#14, `active_inference/docs/decisions/audit-14-meadow-tiers.md`). The page offers rebuilt Complex and Resonant birds that do respond to the song; what their one experiment showed, and what it did not, is in `active_inference/docs/decisions/bird-meadow-complex-resonant.md` (section 8.4).
- Long-horizon multi-bird simulations (>200 ticks across multiple seeds) exceed wall-clock budget on a developer machine and require either smaller alphabets or a substrate change.

The README's first paragraph names this scope explicitly. If you find a claim in the codebase that contradicts this, it's a bug — file an issue.

### L5 hierarchical example

The L5 example ("Hierarchical composition" on the canvas) has an upper block, `meta_agent`, wired into a lower block, `sub_agent`. What that wire does is decided in one place, `WorldModels.Spec.TwoLevelRelease`:

- **`:two_level`**: the wire is executed. The spec compiles to **one agent with a two-level model** (`AgentPlane.BundleBuilder.TwoLevel`), planned by one action, `AgentPlane.Actions.HierarchicalPlan`. On the 11×11 hierarchical maze that is 121 tile states, 64 plans of 3 moves with no look-ahead at the tile level, and an upper level over the maze's 18 regions (`WorldPlane.Regions`, groups of at most 3 tiles). The upper level's prediction of the next region is used as the lower level's preference. State is inferred once, at the tile level; the belief over regions is the tile belief summed by region. The maze reports the region through an optional observation channel, `:region`, which only such an agent's blanket carries. Limits: the agent is defined only while it is at least 0.99 sure which region it is in (below that the action fails with a typed error, in every run mode); mazes with a hidden context (the cue maze) are refused; so are learners, other planners and the other canvas settings listed in `WorkbenchWeb.SpecCompiler`, and a likelihood of more than 1,000,000 entries (64 × regions × tiles).
- **`:design_only`**: the wire is drawn, not executed (#65). The spec compiles to **one flat agent**, its lower level: 121 states, 64 policies, horizon 3, `lookahead: 30`. The upper block is design-only.

The setting is `:two_level`. The two-level model was to be shown to learners only if its experiment passed the gates set beforehand (W1 to W3 of `active_inference/docs/decisions/l5-two-level-model.md`). It ran once, on 18 December 2026, and passed all three: on the 11×11 maze, within 60 moves, the agent reached the goal in 200 of 200 runs with the upper level, 1 of 60 with it off and 2 of 60 with a random next region. A flat agent that looks 30 moves ahead reached the goal in 100 of 100 runs too, in fewer moves (median 16 against 21), so the two-level agent is not better at reaching the goal; it needs no deep look-ahead at the tile level. The run took 1 h 23 min at 13 workers on a busy 16-thread machine, about 3.6 s a move for the two-level agent and 4.5 s for the flat one. Section 8.5 of that document has the full record; the report and receipts are in `active_inference/docs/decisions/evidence/l5/`. An earlier two-level runner was reviewed and rejected because its coupling rewrote the base likelihood A instead of the preferences C (`active_inference/docs/decisions/audit-65-l5-relabel.md`, #65); the sector library it was built on is removed. `AgentPlane.Hierarchical` is something else: a library call (`switch_context/2`) that swaps one agent's preference vector between named contexts, driven by a loop of your own.
---

## 2. Deployment

### Local development

```bash
git clone https://github.com/TMDLRG/TheORCHESTRATEActiveInferenceWorkbench.git
cd TheORCHESTRATEActiveInferenceWorkbench/active_inference
mix deps.get
mix compile --warnings-as-errors
mix test --exclude slow_experiment   # ~60s
mix phx.server                       # → http://localhost:4000/labs/meadow
```

The `PORT` env var is honoured (default 4000); set it when port 4000 is held by another instance. CI does not use it: the test endpoint does not listen (`server: false`).

### Docker compose (full suite)

The repo's top-level `docker-compose.yml` defines one service, `workbench` (the Phoenix release, plus its Mnesia volume). It does not start LibreChat, Qwen or the voice service: `scripts/start_suite` does, using the LibreChat stack in the gitignored `Qwen3.6/librechat/` with the `Qwen3.6/compose.librechat-workshop.yml` overlay, which adds the voice service. See `RUN_LOCAL.md` for service-by-service detail.

### Production (current state)

There is no production deployment. The workbench is **pedagogical-scale only** until the Nx port lands (§4). Self-hosted dev/teaching environments are the supported runtime.

---

## 3. Known capability ceilings

These are real limits, not aspirations. Each one is documented in source somewhere; this section centralises them.

| Limit | Symptom | Root cause | Mitigation |
|---|---|---|---|
| **Step time (no per-action timeout since #141)** | The earlier ComplexBird at depth 2 took about 26 s a step on the 4×4 meadow before #141 (81 policies); on 18 December 2026 it took 0.93-2.3 s (36 policies, see 4.5). Deeper policies and the 8×8 meadow cost more and were not re-measured. A Meadow step is waited for up to 5 minutes; a maze step (Labs, Studio) is stopped at its 28 s budget | Pure-Elixir list matvecs on a 1000-dim observation × 160-state (4×4) / 640-state (8×8) hidden space at depth 2 | Use ConvergentBird at depth 1, or stay at depth 1 until Nx port |
| **Long-horizon multi-bird** | Experiment 2 at full scale (20 seeds × 200 ticks) blows wall-clock | Same root cause: per-tick cost too high for the substrate | `MEADOW_EXPERIMENT_SCALE=smoke` (3 seeds × 30 ticks) is the supported scale until Nx |
| **Beam planner** | A narrow beam can drop the policy the exhaustive planner would choose | Beam search is a heuristic. Its pruning scores policies as the exhaustive planner does only on the default exact inference path; under `:mean_field_vmp` it scores predictive rollouts instead of swept beliefs | Use the exhaustive planner or a wider beam when the choice matters |
| **Maze policy depth** | `enumerate_policies/depth` is `\|A\|^d` exponential — depth 5 with 4 actions = 1024 policies, depth 6 = 4096 | POMDP receding-horizon brute enumeration | Default depth 2-3. A maze model is refused when `AgentPlane.BundleBuilder.step_work/4` exceeds 10,000,000 (about 10 s per step on the measuring machine at moderate load; #91). With four actions the 11x11 maze takes depth 5 up to horizon 5 and depth 4 up to horizon 10; the 3x3 maze takes depth 7 up to horizon 3 |
| **Voice slower than real time (XTTS-v2 on a CPU)** | Narrating a chapter with an XTTS voice leaves minutes of silence between segments. Measured on 18 December 2026 (CPU only, heavily loaded; no GPU tried): a 997-character segment (67.5 s of speech) took 609.5 s, 9.0 times real time; a warm short sentence 17.3 to 19.3 s for 4.7 to 5.8 s of speech; the first sentence after a start 263 s with the model load. A Piper voice made 57.8 s of speech in 3.12 s | The service runs XTTS-v2 on the CPU (`gpu=False`). It used to estimate that segment at 199 s and gave up on `POST /speak` after 300 s | Read chapters with a Piper voice; use XTTS for a short phrase you can wait for. The service now measures each voice (`realtime_factor`, `slow` in `GET /voices`), estimates from it, and `POST /speak` waits twice the estimate plus 30 s between `VOICE_SPEAK_TIMEOUT_MIN_S` (150) and `VOICE_SPEAK_TIMEOUT_MAX_S` (1800); the Narrator warns before a slow voice and shows the wait (RUN_LOCAL.md, "How fast is a voice") |
| **Mnesia disc tables on rename** | If you rename app atoms, on-disk tables get orphaned | Mnesia stores by atom; rename leaves old data | See ADR-001: rename strategy keeps Mnesia atoms unchanged |

Each mitigation is enforced or documented in the codebase. None are silent.

---

## 4. Roadmap: the Nx port milestone (status as of v2-equivalence-proof, 2026-05-07)

The **W1 finding** from the external review panel (Wolpert) named the pure-Elixir list math as the substrate problem. The v2 delta review noted this has graduated from "developer note" to "load-bearing capability constraint" because Experiment 2's call-response hypothesis at depth ≥ 2 is gated by it.

### 4.1 What we attempted

Minimum-viable Nx port: re-implement `ActiveInferenceCore.Math.matvec/2` and `softmax/1` on Nx tensors, (originally planned to be gated behind a `:nx_backend` config flag; **no code reads that flag today** — `Math.Nx` is a standalone, test-only module and the pure-Elixir path is the only one used). The port lives at `apps/active_inference_core/lib/active_inference_core/math/nx.ex`.

### 4.2 What we proved

**Primitive-level numerical equivalence to `1.0e-9`** (the 1000×1152 matvec case asserts `1.0e-7`). `apps/active_inference_core/test/math_nx_test.exs` asserts that `Math.Nx.matvec/2` and `Math.Nx.softmax/1` produce the same results as the pure-Elixir reference on random inputs across edge cases, meadow-scale (1000×64 and 1000×1152) matrices (the 1000×1152 shape is a stress size in the test; real ComplexBird A matrices are 1000×160 on 4×4 and 1000×640 on 8×8), sharply-peaked softmax inputs, and 1000-dim policy logits.

This artifact stands. It is the foundation a future redesign builds on.

### 4.3 What we refuted

**Drop-in primitive replacement does not deliver a speedup.** Wiring `Math.matvec/2` and `Math.softmax/1` to dispatch through `Math.Nx` via `Application.get_env(:active_inference_core, :nx_backend, true)` was prototyped and benchmarked. Result on the ComplexBird depth-2 4×4 meadow tick:

| Path | Wall-clock |
|---|---|
| Pure-Elixir (81 policies, before #141) | ~26 s |
| Nx (BinaryBackend, drop-in dispatch, same conditions) | ~121 s |

Both figures are the prototype's record: they were measured together, with 81 policies (nine actions) and before #141. The pure-Elixir tick has since been re-measured (0.93-2.3 s on 18 December 2026, see 4.5); the Nx prototype has not.

Speedup: **0.22×** (5× slower). The dispatch was reverted. The benchmark file `apps/agent_plane/test/meadow/nx_benchmark_test.exs` now ships as a baseline measurement of the pure-Elixir path only.

**Root cause of the regression.** Per-call `Nx.tensor(...)` / `Nx.to_list(...)` boundary conversions dominate when the kernel itself is small (single matvec on a few thousand elements) and is invoked thousands of times per Plan call. The default BinaryBackend has no SIMD acceleration that would amortise this cost. Beyond the perf hit, accumulated floating-point summation-order differences across the long log-domain matvecs on the inner sweep exceed `1e-6` after composition through `log_eps + matvec + softmax`, even though primitive-level equivalence holds at `1e-9`.

### 4.4 The honest scoping

Drop-in primitive replacement is **the wrong design** for this hot path. To deliver a speedup, the inner sweep must be tensorised as a whole:

1. **Batched matvec across policies.** The per-policy belief sweep does the same matvec shape repeatedly with different inputs. Batch them into a single `Nx.dot` on a 3-tensor.
2. **`defn`-compiled kernels.** Compile the inner update as one `defn` so Nx can fuse ops and skip the conversion boundary inside the kernel.
3. **EXLA or Torchx backend.** The default BinaryBackend is for portability, not speed. EXLA delivers the SIMD/GPU speedup that justifies the conversion overhead in the first place.

This is **multi-week work**, tracked as `v2.1` and not part of the v1.x remediation series. The pure-Elixir path stays as the **pedagogical reference** — readable, no compile-time deps on Nx, suitable for teaching the math from the source equations.

### 4.5 Capability gate, current state

| Configuration | Pure-Elixir tick | Status |
|---|---|---|
| ConvergentBird depth 1 (48 states on 4×4, 224 on 8×8) | about 0.05 s (4×4) or 0.5 s (8×8) per bird | ✅ Live demo, integration test, both pass |
| Complex (rebuilt, `MeadowSong.complex/1`), depth 1, 8×8 meadow (448 states) | 0.85 s per bird alone, 0.60 s with 13 at once (one 16-core Windows PC under other load, 18 December 2026) | ✅ Offered on the 8×8 meadow |
| Resonant (rebuilt, `MeadowSong.resonant/1`), depth 2, 4×4 meadow (288 states) | 0.35 s per bird alone, 0.65 s with 13 at once (same machine and day) | ✅ Offered on the 4×4 meadow. On 8×8 (1344 states) it was not timed and is not offered |
| Earlier Complex / Resonant (`complex_position/1`, `resonant_swap/1`), depth 1, 4×4 meadow | well under a second | Off the page |
| Earlier Complex / Resonant, depth 1, 8×8 meadow (640 states) | about 1.7-2 s per bird (one 16-core Windows PC, 17 December 2026; was about 8-9 s, and 24-28 s in the audit re-check, before actions stopped copying the 138 MB state, #141) | 🟡 Usable with one or two such birds; with three or more a tick passes the page's 5 s snapshot wait, so the grid updates less often |
| Earlier Complex, depth 2, 4×4 meadow (160 states, 36 policies) | 1.7-2.3 s a tick: six runs of `nx_benchmark_test.exs` (tag `:slow_experiment`) on 18 December 2026 gave 2.05, 1.71, 1.68, 1.74, 2.25 and 2.03 s on one 16-thread Windows PC whose CPU was at 100 % from other work; an earlier run that day gave 0.93 s. Was ~26 s with 81 policies before #141 | ✅ Under the 5 s comfort gate; timings depend on machine load. The page does not offer this model |
| Earlier Complex, depth 2, 1000-dim full meadow | tens of seconds, often timeout | 🔴 Substrate ceiling — gated behind `v2.1` |

The timings of the earlier Complex and Resonant models were measured with nine actions, except the depth-2 4×4 Complex tick, re-measured on 18 December 2026 (the row above). Since #14 those birds have six (one song of their own), so depth 2 has 36 policies instead of 81; the other timings have not been re-measured, and the page does not offer those models. The page offers the rebuilt tiers: Complex on the 8×8 meadow and Resonant on the 4×4 (`docs/decisions/bird-meadow-complex-resonant.md`). Their full experiment (1,500 runs, 276,000 bird-ticks) took 2 h 12 min at 13 runs at once.

The 5s acceptance gate originally written into this OPS.md targets the `v2.1` redesigned Nx path, **not** the pure-Elixir reference. Which limit applies depends on the runner:

- **Meadow** episodes call `cmd/2` without options. `AgentPlane.HaltOnError` then runs each action in the calling process with no per-action timeout (#141: Jido's 30 s default ran it in a separate task and copied the whole agent state, 138 MB for an 8×8 Complex bird, there and back). The page waits up to 5 minutes for a step. The same holds for signals to a supervised `AgentServer`, where the caller's 28 s wait is the bound.
- **Maze** episodes (Labs, Studio) give a whole step, all its actions together, a budget of 28 s (`config :workbench_web, :episode_step_budget_ms`) with no retry; signal calls to an `AgentServer` also default to 28 s. The ~26 s tick measured before #141 would have left about 2 s for everything else; the 0.93-2.3 s measured on 18 December 2026 leaves more than 25 s.

Pure-Elixir therefore passes at 4×4 meadow scale at depth 2, since #141 and #14 with room to spare (timings measured on one busy developer machine; yours will differ with load).

---

## 5. Known failure modes (with diagnostics)

### 5.1 (HISTORICAL, fixed in v1.1) Silent Dirichlet learning

**Symptom**: Online L4 Dirichlet updates (`DirichletUpdateA`, `DirichletUpdateB`) appear to run without error but the learned A and B matrices never reflect the agent's actual posterior. Alpha counts grew uniformly across hidden states regardless of `state.marginal_state_belief`.

**Root cause**: Both action modules read `marginal_state_belief` and `prev_marginal_state_belief` from the bundle map; the fields live on agent state. `Map.get(bundle, :marginal_state_belief, ...)` always hit the fallback. DirichletUpdateB was a complete no-op (`q_now` also fell through to nil); DirichletUpdateA reduced to uniform-weighted observation averaging.

**Diagnostic**: Run `mix test apps/agent_plane/test/actions/dirichlet_update_a_test.exs apps/agent_plane/test/actions/dirichlet_update_b_test.exs`. Three positive regression tests now guard against the bug returning. They assert state-dependent alpha deltas, not just "alpha changed."

**Fixed in**: commit `96f4c35` (PR 1 of v1.1-remediation). External review credit: Cantrill C2 finding (v1, unchanged in v2).

### 5.2 LiveView page hangs on auto-tick under load

**Symptom**: `/labs/meadow` shows the live grid but stops updating mid-episode.

**Root cause**: The auto-tick `Process.send_after(self(), :tick, 600)` fires regardless of whether the previous tick completed. Under heavy load (e.g. ComplexBird depth ≥ 2), the tick handler stacks up. LiveView's process mailbox grows and rendering falls behind.

**Diagnostic**: Click "Pause" → "Step" manually a few times. If single steps return cleanly, the math works; the auto-tick is the issue. Use ConvergentBird tier or smaller meadow.

**Mitigation**: Pin tier to `:convergent` or `:simple` for live demos. The plan's substrate framing (§4) addresses this fundamentally.

### 5.3 Mnesia disc table orphaned after schema change

**Symptom**: `world_models` app starts, but spec lookups return `nil` for previously-saved specs.

**Root cause**: Mnesia stores tables by atom name in its data directory (`priv/mnesia/dev` or `priv/mnesia/prod`, or `$MNESIA_DIR`, `/data/mnesia` in Docker). If you (or a future contributor) rename `:world_models_specs`, the old `.DCD` file is orphaned and a fresh empty table is created.

**Diagnostic**: `ls` of that directory shows old `world_models_*.DCD` files alongside new tables.

**Mitigation**: ADR-001 in `_local_guides/` mandates that Mnesia table atoms stay stable across renames. The `:world_models` Elixir app atom can be renamed (and was, in v1.1); the table atoms are preserved with a "legacy name" comment. If you absolutely must rename a table, write a migration shim that copies old → new on first boot.

### 5.4 Phoenix server fails to start with `:eaddrinuse`

**Symptom**: `mix phx.server` exits with `:eaddrinuse` on port 4000.

**Root cause**: Another `mix phx.server` instance, or another local service (often LibreChat at default port), is bound to 4000.

**Diagnostic**: `lsof -i :4000` (or `Get-NetTCPConnection -LocalPort 4000` on Windows).

**Mitigation**: `PORT=4002 mix phx.server`. The endpoint config reads `PORT` env var (added in v1.1).

### 5.5 "This step failed and no bird moved" on `/labs/meadow`

**Symptom**: The run pauses with this message.

**Root cause**: A bird could not perceive, plan or act. The whole tick is dropped, so the birds and the meadow are as they were before it (#107).

**Diagnostic**: The message names the bird, the action and the error. The server log has the same line, starting with `[meadow_episode] tick`.

**Mitigation**: Press Step or Resume to try again. If it fails the same way, the cause is in that bird's model or observation, not in the page.

### 5.6 `stop_suite` ends with "INCOMPLETE" and exit code 1

**Symptom**: The script lists what still runs instead of "Suite stopped."

**Root cause**: Something of the suite survived, or Docker Compose refused the command. Its own message is printed above the list.

**Diagnostic**: `docker ps` shows the containers. The script never ends a container engine's own processes; it names the container that holds the port.

**Mitigation**: Fix what Compose reports and run the script again.

---

## 6. CI and verification

The fast verification suite is what should pass on every PR before merge:

```bash
cd active_inference
mix compile --warnings-as-errors
mix test --exclude slow_experiment --exclude qwen_live --exclude flaky
```

Acceptance: 0 failures in all seven apps: `apps/active_inference_core/test/`, `apps/agent_plane/test/`, `apps/composition_runtime/test/`, `apps/shared_contracts/test/`, `apps/workbench_web/test/`, `apps/world_models/test/` and `apps/world_plane/test/`. The `apps/workbench_web/test/` LiveView assertions occasionally drift behind UI changes — see §7 for the maintenance discipline.

The slow-tagged experiments (`mix test --include slow_experiment`) run at smoke scale by default (~5 minutes). Full-scale (`MEADOW_EXPERIMENT_SCALE=full`) runs in tens of minutes to hours and is gated to manual invocation.

`.github/workflows/ci.yml` runs this on every pull request. A second job runs each app's tests from its own folder, because the umbrella run cannot see an app that no longer works on its own (#74).

---

## 7. Maintenance discipline

### 7.1 Audit-anchor-as-source-code-test pattern

Every claim that lives in a docstring or design document should have a corresponding test in `apps/agent_plane/test/meadow/` (or sibling app test dirs) that enforces the claim at the source-code or mathematical-property level. The five existing exemplars:

- `vfe_bound_test.exs` — `F[q] >= -ln p(y)` against brute-force forward algorithm
- `elbo_bound_test.exs` — `ELBO[q] <= ln p(y)`
- `q_vs_p_naming_test.exs` — production and audit code paths can't accidentally merge
- `blanket_ci_test.exs` — inter-agent Markov blanket is a real CI partition (replay-determinism test)
- `no_thermo_overclaim_test.exs` — source-code lint for thermodynamic overclaims

The external review panel called this triad "the most valuable single artifact in the codebase" and recommended adoption by their own Ecphory project. New audit anchors should follow the same pattern: name the claim, write a test that fails when the claim drifts, run it in CI.

### 7.2 LiveView test drift

The LiveView tests in `apps/workbench_web/test/live/` and `apps/workbench_web/test/workbench_web/live/` assert on rendered HTML strings. When the UI improves (e.g. placement-list format change in v1.0 → v1.1), the assertions need to be updated in the same commit. The tests that had drifted by v1.1 (assertions in `meadow_live_test.exs` and `api_catalog_test.exs`) were updated in commit a1d594b (`test: align LiveView + api_catalog assertions with current UI`); none is skipped or excluded now, so CI fails on a drifted assertion. Updating them with the UI should be a discipline going forward, not a dedicated maintenance pass.

### 7.3 The public-review loop

The workbench was published 2026-05-07 with a public ask for community validation (dev.to article + LinkedIn). An external panel responded within 24 hours with findings; this OPS.md and the v1.1-remediation tag are the visible response. The same loop should remain open for future findings — file an issue, expect a thoughtful response, expect named limits to be honoured.

---

## 8. Reference

- **Repo**: https://github.com/TMDLRG/TheORCHESTRATEActiveInferenceWorkbench
- **Latest published artifact**: dev.to https://dev.to/tmdlrg/bird-meadow-a-multi-agent-active-inference-world-id-like-the-community-to-poke-holes-in-1aod
- **Mathematical source**: Parr, Pezzulo & Friston (2022) *Active Inference*, MIT Press (CC BY-NC-ND)
- **Code license**: MIT (see `LICENSE`). The book text and figures under `priv/book` and `priv/static/book` keep their CC BY-NC-ND 4.0 license; the audio episodes there are this project's own scripted, synthetic-voice productions about the book (see `NOTICE`).
- **External review credits**: see `_local_guides/` for ADR-001 and the audit-anchor pattern guide

---

*OPS.md last revised in v1.1-remediation (2026-05-07). This document is part of the public-science maintenance contract — keep it honest about what works, what doesn't, and what's deferred.*
