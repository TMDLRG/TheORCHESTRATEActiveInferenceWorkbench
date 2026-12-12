# PR-3 paired benchmark: τ=0 prior wiring (issue #4)

> **CORRECTION (issues #148, #6).** The first version of this benchmark passed
> `action_selection: :argmax` to `BundleBuilder.for_maze/1`, which silently dropped
> it, so every run was ONE stochastic sample (not deterministic as claimed below)
> and the published table/paired counts were sample-dependent. The harness now puts
> `:argmax` on the bundle explicitly, runs the first config twice and fails if the
> rows differ, and stamps each row with its commit. All arms were re-run; the
> corrected results are in **“Verdict (corrected rerun)”** at the bottom. The
> original verdict is kept below, marked superseded.

Pre-registered **before** any arm was run. Verdict is recorded at the bottom of
this file next to the gates.

## Question
Does restoring `ln D` in the state sweep (#4) with the *predictive* prior
`B[a_{t-1}] · q_{t-1}` (shared by Perceive/Plan) keep or improve the agent's
localization and goal-reaching compared with the pre-PR-3 math?

## Arms (the ONLY variable is the inference/prior code; world, bundle, seed, selection are identical)
| Arm | Code state | τ=0 prior |
|---|---|---|
| `OLD` | `origin/master` (c4b3973) math + Perceive | none (D inert) |
| `BROKEN` | `036c84b` (#4 fix before the review) | Plan: previous belief un-propagated; Perceive: original D |
| `FIXED` | `HEAD` of `fix/pr3-core-math` | `B[a_{t-1}] · q_{t-1}` (AgentPlane.Prior) |

## Design
- Worlds: every maze in `WorldPlane.Worlds.all/0`.
- Grid per world: `horizon = policy_depth ∈ {1, 2, 3}` × `preference_strength ∈ {2.0, 4.0}`
  (6 configs per world).
- `action_selection: :argmax` (v1 did NOT apply it — see the correction above; v2 asserts it and self-checks determinism) so a run is deterministic. Repeating seeds would add nothing, so the
  independent units are the (world × depth × preference) configs, N = 6 × #worlds (target ≥ 30).
- Up to 30 steps per run, `mode: :pure` Episode.
- Logged per run: lag-corrected localization hit (belief argmax at tick t == flat index of the
  position **at observation time**, i.e. before the tick's action), mean probability on the true
  state, goal reached, steps to goal.

## Metrics
- **L** = mean localization hit rate over a run, averaged over configs.
- **R** = fraction of configs that reach the goal within 30 steps.
- Paired per-config comparison against `OLD`: wins / ties / losses on L and on R.

## Gates (conjunctive)
**PASS** — ALL of:
1. `L(FIXED) ≥ L(OLD) − 0.02` (non-inferior localization);
2. `R(FIXED) ≥ R(OLD) − 0.05` (non-inferior goal reaching);
3. no world where `FIXED` is worse than `OLD` on **both** L (by > 0.10) and R;
4. `L(FIXED) > L(BROKEN)` (the review's fix is a measurable improvement over the pre-review code).

**FALSIFIES** — ANY of: `L(FIXED) < L(OLD) − 0.05`, or `R(FIXED) < R(OLD) − 0.10`, or gate 4 fails.
(Between PASS and FALSIFIES is recorded as PARTIAL and reported as such.)

## Receipt
Raw per-run JSON: `docs/benchmarks/pr3_<ARM>.json`; harness: `docs/benchmarks/pr3_benchmark_test.exs.txt`.

## Verdict (ORIGINAL — superseded, measured with stochastic action sampling)
**PASS** (all four gates; neither FALSIFIES condition). 36 configs per arm (6 worlds × depth {1,2,3} × preference {2.0, 4.0}), 0 failed runs. Receipt: commit f2310ef (FIXED), c4b3973 math (OLD), 036c84b (BROKEN); raw runs in `docs/benchmarks/pr3_{OLD,BROKEN,FIXED}.json`; harness `docs/benchmarks/pr3_benchmark_test.exs.txt`.

| Arm | L (localization) | mean p(true state) | R (goal reached) | steps to goal (reached runs) |
|---|---|---|---|---|
| OLD | 0.641 | 0.599 | 0.278 | 8.2 |
| BROKEN | 0.357 | 0.357 | 0.389 | 12.7 |
| FIXED | **0.885** | **0.871** | 0.250 | 12.3 |

Paired per config, FIXED vs OLD: localization **32 wins / 0 ties / 4 losses**; goal reached 1 win / 33 ties / 2 losses. FIXED vs BROKEN: localization 33 / 0 / 3; goal 2 / 27 / 7. BROKEN vs OLD localization 6 / 1 / 29, i.e. the pre-review #4 fix was a large regression (as the lab-team review found) and the predictive prior removes it and goes beyond OLD.

**Caveats (not spun):**
- Gate 2 passes narrowly (0.250 vs a 0.228 floor). The reach difference (1 win / 2 losses over 36 pairs) is not distinguishable from noise, but it is not an improvement either.
- Goal reaching is poor in **every** arm (25-39% within 30 steps; 0% on forked_paths, deceptive_dead_end and hierarchical_maze in all three). This change fixes *where the agent believes it is*; it does not make the planner a good navigator.
- `frog_pond` reached the goal in 2 of 6 configs under OLD and 0 of 6 under FIXED (L still rose 0.56 → 0.87). Worth a separate look; this benchmark cannot say why.
- `action_selection: :argmax` makes each run deterministic, so the units are configs (N = 36), not seeds. Localization is lag-corrected to the position at observation time; cells with identical wall signatures are inherently ambiguous in every arm.

## Verdict (corrected rerun, deterministic `:argmax`)
Harness v2 (`docs/benchmarks/pr3_benchmark_test.exs.txt`), 36 configs per arm, 0 failed runs, determinism self-check passed on every arm. Arms are pinned to commits: OLD = `c4b3973`, BROKEN = `036c84b`, FIXED = `d698f26` (master after PR #103), FIXED2 = `db515c1` (this series: Gauss-Seidel sweep, Perceive/Plan consistency, etc.). Raw rows (with commit stamp): `docs/benchmarks/pr3_{OLD,BROKEN,FIXED,FIXED2}.json` (the v1 stochastic rows are in git history).

| Arm | L (localization) | mean p(true state) | R (goal reached) | steps to goal (reached runs) |
|---|---|---|---|---|
| OLD | 0.668 | 0.636 | 0.167 (6/36) | 2.0 |
| BROKEN | 0.406 | 0.402 | 0.333 (12/36) | 3.0 |
| FIXED | **0.972** | **0.963** | 0.222 (8/36) | 2.5 |
| FIXED2 | 0.972 | 0.963 | 0.222 (8/36) | 2.5 |

Paired per config (wins/ties/losses): FIXED vs OLD localization **28/7/1**, goal **2/34/0**; FIXED vs BROKEN localization 28/8/0, goal 0/32/4; OLD vs BROKEN localization 20/8/8 (OLD better), goal 0/30/6 (BROKEN better). FIXED2 vs FIXED: 0/36/0 on both — **row-for-row identical**.

Gates (pre-registered above): (1) L(FIXED) 0.972 ≥ 0.648 ✔; (2) R(FIXED) 0.222 ≥ 0.117 ✔; (3) no world where FIXED is worse than OLD on both L (by > 0.10) and R ✔ (every world has dL ≥ 0, dR ≥ 0); (4) L(FIXED) 0.972 > L(BROKEN) 0.406 ✔. Neither FALSIFIES condition holds. **Verdict: PASS** — the PASS conclusion survives the faithful deterministic rerun, but the specific numbers and several caveats in the original were wrong:

- The original table (L 0.885 / R 0.250, paired 32/0/4 and 1/33/2) was one stochastic sample; the deterministic numbers are L 0.972 / R 0.222 with paired 28/7/1 and 2/34/0, matching the auditor's independent rerun.
- `frog_pond`: OLD reached the goal in **0/6** configs, BROKEN 6/6, FIXED 2/6. The original caveat (“2/6 under OLD, 0/6 under FIXED”) was backwards. The reach improvement over OLD comes entirely from `frog_pond`; goal reaching is still 0% on corridor_turns, forked_paths, deceptive_dead_end and hierarchical_maze in every arm except where noted.
- Goal reaching is *lower* in FIXED (0.222) than BROKEN (0.333): BROKEN reaches `frog_pond` 6/6. The localization gain does not translate to navigation; R differences (2 wins / 0 losses vs OLD) are small and not distinguishable from noise at N = 36.
- **Attribution (per-fix arms, measured):** `c4b3973..036c84b` is six commits. One arm per cumulative commit (same harness, argmax, 36 configs, 0 failures) gives:

  | Arm (cumulative through) | L | R |
  |---|---|---|
  | OLD `c4b3973` | 0.668 | 0.167 |
  | + #4 `9a1c475` (τ=0 `ln D` in the sweep) | 0.406 | 0.333 |
  | + #11 `b94e91d` (EFE sign) | 0.406 | 0.333 |
  | + #10 `fa4809c` (Perceive/Plan one model) | 0.406 | 0.333 |
  | + cap `e1ed5ae` and #50 `01e61ff` | 0.406 | 0.333 |
  | = BROKEN `036c84b` (+ #51) | 0.406 | 0.333 |

  Every one of these arms is row-for-row identical to BROKEN, so the whole localization drop vs OLD (paired 8/8/20) and the `frog_pond` reach gain (0/6 → 6/6) appear at the #4 commit itself and nothing in #11/#10/#50/#51 changes this benchmark. The original "the pre-review #4 fix was a regression" statement is therefore **supported**; what was unsupported was the old table's numbers, not the attribution. (The earlier edit of this document that withdrew the attribution is superseded by this measurement.)
- **Series check:** an arm with all of the engine changes through #256 (Gauss-Seidel sweep, Perceive/Plan consistency, sparse messages, wall-hit likelihood fix, learned-A ambiguity, warm-start validity; commit `cbfb768`, `docs/benchmarks/pr3_FIXED3.json`) is again row-for-row identical to FIXED (L 0.972, R 0.222): none of those changes moves this benchmark.
- The pre-registration named `HEAD`; the FIXED arm here is pinned to `d698f26` and the receipt rows now carry their commit. Per-run RNG seeds are not applicable (argmax, no sampling).
- **FIXED2 does not differ from FIXED**: this benchmark has sharp wall-signature likelihoods, so the posterior is insensitive to the sweep schedule. It therefore provides no evidence about the Gauss-Seidel change (that is covered by the VFE-monotonicity regression tests instead), only that it does not regress these 36 configs.

## Re-run after redesigning `deceptive_dead_end` (issue #67)
The fixture is now a real Manhattan-local-minimum trap (see `Worlds.deceptive_dead_end/0`). Same harness and 36 configs; receipt `docs/benchmarks/pr3_after_67.json`. Overall L = 0.972 and R = 0.222, per-world L and goal counts are unchanged from the previous run (`deceptive_dead_end`: L 1.000, 0/6 reach the goal within 30 steps, as before). The agent's C rewards only the goal observation, so the trap does not change its measured localization or goal reaching in this grid; it is a property of the world for recipes and policies that follow the goal bearing.

## Re-run after widening the maze observation (issue #52)
The maze observation grew from 64 to 640 codes (goal-cue direction and the start-tile bit are now observed and modelled in A). Same harness, same 36 configs, `:argmax`, FIXED code on both sides; the only variable is the #52 change. Receipts: `docs/benchmarks/pr3_after_master_before52.json` (before) and `docs/benchmarks/pr3_after_52.json` (after).

| | L (localization) | mean p(true state) | R (goal reached) | steps to goal (reached runs) |
|---|---|---|---|---|
| before #52 | 0.972 | 0.961 | 0.222 | 2.5 |
| after #52 | 0.972 | 0.968 | 0.222 | 2.5 |

Per-config paired comparison on L: 0 wins / 36 ties / 0 losses; on R: no config gained or lost the goal. Only the mean probability on the true state moves (+0.007). The low R is not new (it is the same before and after); it comes from the harness's 30-step/`:argmax` setup on the larger mazes.

## Current master vs the corrected table (all six worlds, after #52 and #67)
Same harness, same 36 configs, `:argmax`. Left of each arrow: the corrected rerun (`pr3_FIXED2.json`); right: current code (`pr3_after_67.json`: 640-code observation + the redesigned deceptive maze).

| world | runs | L (localization) | mean p(true) | goal reached |
|---|---|---|---|---|
| ALL | 36 | 0.972 -> 0.972 | 0.963 -> 0.963 | 8 -> 8 of 36 |
| corridor_turns | 6 | 1.000 -> 1.000 | 0.972 -> 0.952 | 0 -> 0 of 6 |
| deceptive_dead_end | 6 | 1.000 -> 1.000 | 0.991 -> 1.000 | 0 -> 0 of 6 |
| forked_paths | 6 | 1.000 -> 1.000 | 0.997 -> 0.997 | 0 -> 0 of 6 |
| frog_pond | 6 | 0.833 -> 0.833 | 0.828 -> 0.834 | 2 -> 2 of 6 |
| hierarchical_maze | 6 | 1.000 -> 1.000 | 0.997 -> 0.997 | 0 -> 0 of 6 |
| tiny_open_goal | 6 | 1.000 -> 1.000 | 0.994 -> 0.996 | 6 -> 6 of 6 |

Localization and goal reaching are unchanged in every world; only p(true state) moves slightly (corridor_turns 0.972 -> 0.952 is the one decrease; deceptive_dead_end 0.991 -> 1.000 the largest gain).

## Re-run with the noisy frog_pond cue (issue #66)
`frog_pond` now emits a goal cue that is wrong 25% of the time (`cue_noise`), deterministic per run id, tick and tile. Same harness, 36 configs, `:argmax`, default bundle cue reliability 0.9 (the recipe sets 0.75). Receipt `docs/benchmarks/pr3_after_66.json`; left of each arrow is the previous section (`pr3_after_67.json`). The other worlds moved slightly in p(true) because master also changed between the two runs.

| world | L | mean p(true) | goal reached |
|---|---|---|---|
| ALL | 0.972 -> 0.972 | 0.963 -> 0.968 | 8 -> 8 of 36 |
| corridor_turns | 1.000 -> 1.000 | 0.952 -> 0.957 | 0 -> 0 of 6 |
| deceptive_dead_end | 1.000 -> 1.000 | 1.000 -> 1.000 | 0 -> 0 of 6 |
| forked_paths | 1.000 -> 1.000 | 0.997 -> 0.999 | 0 -> 0 of 6 |
| frog_pond | 0.833 -> 0.833 | 0.834 -> 0.854 | 2 -> 2 of 6 |
| hierarchical_maze | 1.000 -> 1.000 | 0.997 -> 1.000 | 0 -> 0 of 6 |
| tiny_open_goal | 1.000 -> 1.000 | 0.996 -> 0.999 | 6 -> 6 of 6 |

Localization and goal reaching are unchanged in every world, including frog_pond (L 0.833, 2/6 reach the goal), so the noisy cue does not hurt the deterministic benchmark.

## Addendum: the exact filtering path (`:marginal_message_passing`, issue #28 item 7)
The mean-field sweep sends messages from future slots that carry no observation back into tau = 0 (an echo through a near-identity B), which over-sharpens any factor the observation does not constrain. The exact path computes tau = 0 as `softmax(ln D + ln A[o])`, later slots as the exact predictive `B s_prev`, and uses the matching marginal VFE term. Same harness (argmax, 36 configs, 0 failures, commit-stamped rows in `docs/benchmarks/pr3_MARGINAL.json`), arm selected with `BENCH_PATH=marginal_message_passing`:

| Arm | commit it ran on | L | mean p(true) | R | steps to goal |
|---|---|---|---|---|---|
| FIXED (mean-field, 64-code observation) | `130a16d` (master at the time) | 0.972 | 0.963 | 0.222 (8/36) | 2.5 |
| MARGINAL (exact path, 64-code observation, `pr3_MARGINAL.json`) | `8fceb00` (this branch, built before #52 landed) | 1.000 | 0.996 | 0.583 (21/36) | 5.1 |
| FIXED after #52 (mean-field, 640-code observation, `pr3_after_52.json`) | master after #52 (`a2920c7`) | 0.972 | 0.968 | 0.222 (8/36) | 2.5 |
| MARGINAL after #52 (exact path, `pr3_MARGINAL_after_52.json`) | `5c36cf9` (this branch merged with master incl. #52) | 1.000 | 0.996 | 0.556 (20/36) | 5.2 |
| FIXED after #52 + #67 (mean-field, redesigned deceptive maze, `pr3_after_67.json`) | master after #67 | 0.972 | 0.963 | 0.222 (8/36) | 2.5 |
| **MARGINAL after #52 + #67 (exact path, `pr3_MARGINAL_after_67.json`) — latest tree** | `e7a8617` (this branch merged with master incl. #301/#67) | **1.000** | **0.996** | **0.444** (16/36) | 4.8 |

The like-for-like comparison is the last two rows (same code except the path, 640-code maze observation, redesigned deceptive maze, harness v2, argmax, 36 configs, 0 failures). Paired MARGINAL vs mean-field on that tree: localization 2 wins / 34 ties / 0 losses; goal reaching **8 / 28 / 0**. Per world (goal reached out of 6): tiny_open_goal 6, corridor_turns 4 (was 0), forked_paths 0, deceptive_dead_end 0 (the redesigned maze: the earlier 4/6 on the old maze did not carry over), hierarchical_maze 0, frog_pond 6 (was 2). Earlier arms on the pre-#67 trees (rows above) gave goal reaching 0.583 and 0.556; the headline for the code that merges is **0.444 vs 0.222**. The pre-registered gates are met with margin (L ≥ OLD − 0.02, R ≥ OLD − 0.05, no world worse than OLD on both, L > BROKEN).

**Default and provenance.** `:marginal_message_passing` is the default path; `inference_path: :mean_field_vmp` selects the previous behaviour per bundle (tested). This supersedes the 2026-05-25 UNI path ruling as the default: the user directed that the mean-field saturation be fixed properly instead of being defended by that ruling (issue #28 item 7). The ruling's consistency requirement still holds inside each path (one transition form per path, never blended; build gate #4).
Caveats: one run per config (argmax is deterministic); forked_paths and hierarchical_maze are still never solved by either path.
