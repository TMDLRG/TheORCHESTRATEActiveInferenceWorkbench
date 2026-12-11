# PR-3 paired benchmark: τ=0 prior wiring (issue #4)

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
- `action_selection: :argmax` so a run is deterministic. Repeating seeds would add nothing, so the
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

## Verdict
_(to be filled in after the run)_
