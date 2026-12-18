# Audit leftover #91: a step-work budget for maze models

Written 18 December 2026. Branch `feat/bird-song-and-l5-two-level`. Elixir 1.20.4, Erlang/OTP 29,
Windows 11, Intel Core i7-10700T (8 cores, 16 threads). The measurements were taken and the change was
written by an AI agent; no person has reviewed either.

## 1. What was found

- `AgentPlane.BundleBuilder.check_model_budget!/4` caps a model at 50,000 policies and at 2,000,000 belief
  entries (`policies * (horizon + 1) * n_states`). That bounds memory. It does not bound time.
- `/world` takes a planning horizon of 1 to 10 and a policy depth of 1 to 7 from any visitor. Four actions
  at depth 7 and horizon 10 on the 3x3 maze are 16,384 policies and 1,622,016 belief entries, inside both
  caps. One planning call for that model took 20.1 s here (30.9 s in the audit re-check earlier the same
  day). `issue_42_test.exs` called 4^7 = 16,384 policies a depth "the UI legitimately allows".
- The Builder, Labs and Studio hand a visitor's depth and horizon to the same maze builder
  (`WorkbenchWeb.SpecCompiler` -> `BundleBuilder.for_maze/1`), with a horizon of up to 20.
- A step that runs longer than 28 s is stopped and reported (`:episode_step_budget_ms`), so a page does
  not hang for ever. The visitor still waits half a minute to be told so.

## 2. Measurements

Two things were timed. Both use bundles built the way `/world` builds them
(`BundleBuilder.for_maze/1` with `SharedContracts.Blanket.maze_default()`, preference strength 4.0,
wall-hit penalty 4.0), on mazes of `WorldPlane.Worlds`.

**The load on the machine changed during the day, by a factor of up to ten.** Other programs were
running throughout. From the second table on, a fixed list computation was timed before and after each
row (the "load reference", 60 passes of map-and-sum over 20,000 floats). It took 56 to 176 ms while the
table of 2.2 was taken (mostly 65 to 107), and 154 to 1,049 ms later. A row is only comparable with a row
that has a similar reference.

### 2.1 One planning call

`ActiveInferenceCore.DiscreteTime.choose_action(bundle, %{}, [], 0)`, the call the finding was measured
with: a cold start, no observation. Milliseconds. "First run" is one script at the start of the session
(no load reference yet; processor load about 36 percent). "Later runs" are three repeats later in the
session.

| maze | depth | horizon | look-ahead | policies | states | first run | later runs |
|---|---|---|---|---|---|---|---|
| 3x3 | 3 | 3 | 30 | 64 | 9 | 58 | |
| 3x3 | 5 | 5 | 0 | 1,024 | 9 | 1,175 | 507, 466, 408 |
| 3x3 | 5 | 10 | 0 | 1,024 | 9 | 3,957 | 1,992, 1,900, 1,860 |
| 3x3 | 6 | 10 | 0 | 4,096 | 9 | 6,520 | 6,096, 5,697, 6,634 |
| 3x3 | 7 | 3 | 0 | 16,384 | 9 | 1,716 | 3,461, 3,670, 1,776 |
| 3x3 | 7 | 10 | 0 | 16,384 | 9 | 20,075 | |
| 7x6 (forked paths) | 6 | 3 | 0 | 4,096 | 42 | | 1,307, 1,222, 1,137 |
| 7x6 | 5 | 5 | 0 | 1,024 | 42 | | 1,834, 1,946, 1,740 |
| 7x6 | 5 | 10 | 0 | 1,024 | 42 | | 7,601, 7,740, 7,045 |
| 7x6 | 4 | 10 | 0 | 256 | 42 | | 1,920, 1,777, 1,922 |
| 11x11 | 3 | 3 | 30 | 64 | 121 | 424 | |
| 11x11 | 3 | 3 | 0 | 64 | 121 | 383 | |
| 11x11 | 3 | 10 | 0 | 64 | 121 | 2,331 | 7,056, 8,425, 8,216 |
| 11x11 | 4 | 4 | 0 | 256 | 121 | 1,576 | |
| 11x11 | 4 | 10 | 0 | 256 | 121 | 7,540 | 7,623, 6,882, 10,541 |
| 11x11 | 5 | 5 | 0 | 1,024 | 121 | 6,087 | 7,443, 7,653, 6,939 |
| 11x11 | 5 | 10 | 0 | 1,024 | 121 | 26,466 | |
| 11x11 | 6 | 3 | 0 | 4,096 | 121 | 3,218 | 3,182, 3,129, 3,738 |

The 11x11 maze at depth 3, horizon 3 and look-ahead 30 is the setting of the L5 example and of the
`/world` defaults. Depth 5, horizon 5 on it is the L2 example. The last three "later runs" of the
11x11 maze at depth 3 and horizon 10 were taken as the load rose; they are three times the first run.

What the table shows:

- The time does not follow `policies * horizon`. Depth 7 at horizon 3 on the 3x3 maze (49,152 policy
  steps) took 1.7 s; depth 5 at horizon 10 (10,240 policy steps) took 1.9 to 4.0 s. A plan deeper than
  the horizon only uses its first `horizon` actions, so its policies share every belief they predict.
- A rough fit offered with the finding, `policy steps * (190 us + 0.2 us * n_states^2)`, does not
  hold. It gives 38 s for the 11x11 maze at depth 6 and horizon 3 (measured 3.2 s) and 16 s for depth 5
  and horizon 5 (measured 6.1 s). The cost grows about in proportion to the number of states, not to its
  square: the maze's transition matrix is sparse, and the product with the likelihood is 640 observations
  times the states.

### 2.2 One whole step

What a visitor waits for is a step: observation, Perceive, Plan, Act. It was timed through
`WorkbenchWeb.Episode` in `:pure` mode, as `/world` and Labs run it, with the event log and the bus
started as dev and prod start them, look-ahead 30, under `MIX_ENV=test mix run`. Two consecutive steps
per row, milliseconds. "At reference" divides by `mean load reference / 80 ms`. "Estimate" is the
estimate of section 3, in the same unit.

| maze | depth | horizon | policies | states | step 1, step 2 | load reference before/after | at reference | estimate | measured / estimate |
|---|---|---|---|---|---|---|---|---|---|
| 3x3 | 6 | 1 | 4,096 | 9 | 1,484, 1,334 | 165/176 | 696, 626 | 841 | 0.83, 0.74 |
| 3x3 | 7 | 1 | 16,384 | 9 | 6,272, 6,574 | 159/98 | 3,905, 4,093 | 7,834 | 0.50, 0.52 |
| 3x3 | 6 | 3 | 4,096 | 9 | 1,135, 1,416 | 85/98 | 992, 1,238 | 1,306 | 0.76, 0.95 |
| 3x3 | 7 | 3 | 16,384 | 9 | 7,284, 7,448 | 81/76 | 7,423, 7,590 | 9,627 | 0.77, 0.79 |
| 3x3 | 6 | 6 | 4,096 | 9 | 2,065, 2,046 | 75/72 | 2,248, 2,227 | 3,518 | 0.64, 0.63 |
| 3x3 | 5 | 5 | 1,024 | 9 | 463, 462 | 63/83 | 507, 506 | 754 | 0.67, 0.67 |
| 3x3 | 5 | 10 | 1,024 | 9 | 1,647, 1,346 | 98/74 | 1,532, 1,252 | 2,505 | 0.61, 0.50 |
| 3x3 | 4 | 10 | 256 | 9 | 455, 499 | 65/78 | 509, 558 | 695 | 0.73, 0.80 |
| 3x3 | 6 | 10 | 4,096 | 9 | 4,263, 5,124 | 56/81 | 4,979, 5,984 | 9,121 | 0.55, 0.66 |
| 7x6 | 6 | 1 | 4,096 | 42 | 2,249, 2,454 | 91/79 | 2,117, 2,310 | 2,467 | 0.86, 0.94 |
| 7x6 | 6 | 3 | 4,096 | 42 | 4,747, 4,615 | 70/95 | 4,603, 4,475 | 4,639 | 0.99, 0.96 |
| 7x6 | 5 | 5 | 1,024 | 42 | 4,353, 3,157 | 92/121 | 3,270, 2,371 | 3,411 | 0.96, 0.70 |
| 7x6 | 5 | 10 | 1,024 | 42 | 10,428, 10,751 | 94/84 | 9,373, 9,664 | 11,582 | 0.81, 0.83 |
| 7x6 | 4 | 10 | 256 | 42 | 3,355, 3,279 | 80/86 | 3,234, 3,160 | 3,234 | 1.00, 0.98 |
| 11x11 | 6 | 1 | 4,096 | 121 | 6,602, 7,416 | 89/107 | 5,389, 6,054 | 6,360 | 0.85, 0.95 |
| 11x11 | 6 | 3 | 4,096 | 121 | 11,214, 12,189 | 85/79 | 10,940, 11,892 | 12,617 | 0.87, 0.94 |
| 11x11 | 5 | 3 | 1,024 | 121 | 2,313, 2,902 | 65/91 | 2,372, 2,976 | 3,328 | 0.71, 0.89 |
| 11x11 | 5 | 5 | 1,024 | 121 | 9,883, 8,761 | 92/86 | 8,884, 7,875 | 9,771 | 0.91, 0.81 |
| 11x11 | 4 | 6 | 256 | 121 | 4,484, 4,376 | 72/105 | 4,053, 3,956 | 4,603 | 0.88, 0.86 |
| 11x11 | 4 | 10 | 256 | 121 | 30,265, then stopped at 43 s | 118/358 | not used | 9,311 | |
| 11x11 | 3 | 10 | 64 | 121 | 17,657, 13,345 | 1049/620 | not used | 2,571 | |

The last two rows were taken as the load rose and were left out of the fit.

A whole step costs more than the planning call of 2.1: Perceive sweeps the beliefs before Plan does, and
every policy passes through several instrumented function calls. For 16,384 policies at horizon 3 on the
3x3 maze the planning call took 1.7 to 3.7 s and the step 7.3 to 7.4 s.

Two more runs of the heaviest model that ships, the L2 example's size on the 11x11 maze (depth 5,
horizon 5), in the same hours: 13,829 and 11,428 ms (reference 147/103), 11,615 and 10,017 ms (98/88).
Without the event log: 12,160 and 9,185 ms (144/98), 8,153 and 7,301 ms (141/78).

## 3. The estimate and the bound

`BundleBuilder.step_work(n_actions, depth, horizon, n_states)`, with `policies = n_actions^depth`:

    6 * policies + policies^2 / 45
    + 6 * policies * (horizon + 1) * n_states
    + 32 * distinct * n_states

    distinct = sum over tau = 1..horizon of n_actions^min(tau, depth)

- The third term is the belief tables, the number the memory cap already counts: every sweep and every
  free-energy pass walks them.
- `distinct` counts the predicted beliefs that can differ. Policies that share their first `tau` actions
  share the belief at step `tau`, and the planner computes the expected free energy of each distinct
  belief once. Each costs one product with the likelihood matrix (640 observations by `n_states`).
- The squared term was measured, not derived: 16,384 policies cost about six times what 4,096 did.
- The unit is about one microsecond at a load reference of 80 ms.

The weights were chosen by a linear program over the 38 step times of 2.2 (at reference), under two
conditions: the estimate is never below a measured step, and never more than twice one. Among the weights
that meet both, the ones that give the smallest estimate for the heaviest shipped model were taken, then
rounded. Measured over estimate runs from 0.50 to 1.00 in the table. The estimate is loosest on the 3x3
maze, which has three open tiles, so many of the beliefs counted as distinct are in fact equal.

**The bound: `step_work` may not exceed 10,000,000**, which is about ten seconds per step at that load
reference. It was set by what ships: the L2 example on the 11x11 maze costs 9,771,397, and nothing that
ships may be refused. So the bound is the smallest round number above the heaviest shipped model. A model
over it is refused with an `ArgumentError`, like the memory caps, after them (their messages are
unchanged). The message names the largest policy depth that fits at the given horizon and the largest
horizon that fits at the given depth, for example:

    planning work for 16384 policies x horizon 10 on 9 states is about 3.6 times what one decision may
    cost (a budget of about 10 s per decision on the machine it was measured on). Lower policy_depth to
    6 or less, or horizon to 3 or less. A smaller maze or fewer actions also lowers it.

`/world` shows it as "Model too large to build: ..." (the flash that issue #90 added); the spec compiler
returns it as `{:error, {:invalid_params, message}}`, which the Builder, Labs and Studio print.

Where it is checked:

- `BundleBuilder.for_maze/1`, after `check_model_budget!/4`. That covers `/world` (and `/run`, the same
  page), the spec compiler, and the two-level builder, which builds its lower level with `for_maze/1`.
- `AgentPlane.Actions.SophisticatedPlan`, for an exhaustive search: it plans over
  `n_actions^horizon` policies at that horizon, the work of a maze model of that depth and horizon. It
  already applied the memory caps there. This was not in the finding; it is the same hole one block
  further on (a Builder spec with a small model and an exhaustive planner of horizon 7).

## 4. What is still allowed

The largest horizon (up to the Builder's 20) that is built at each depth, four actions:

| maze | states | depth 1-3 | depth 4 | depth 5 | depth 6 | depth 7 |
|---|---|---|---|---|---|---|
| 3x3 tiny open goal | 9 | 20 | 20 | 20 | 10 | 3 |
| 5x3 frog pond | 15 | 20 | 20 | 20 | 7 | 1 |
| 5x5 corridor turns | 25 | 20 | 20 | 13 | 6 | none |
| 7x6 forked paths, deceptive dead end | 42 | 20 | 20 | 9 | 5 | none |
| 5x5 cue maze (two contexts) | 50 | 20 | 20 | 8 | 5 | none |
| 11x11 hierarchical maze | 121 | 20 | 10 | 5 | 2 | none (memory cap) |

With three actions depth 8 is reachable on the smaller mazes, with two actions depth 10; the estimate
counts policies, not depth.

Everything that ships is inside: the `/world` defaults (depth 3, horizon 3) on every maze, the five
example specs on every maze they compiled on before (L2 on the 11x11 maze is the heaviest, 0.98 of the
bound; the next is L2 on the cue maze, 0.41), the two-level L5 agent, and the 43 runnable cookbook
recipes (the other 8 of the 51 are worked examples with no run; the largest model is
`sophisticated-plan-tree-search`, depth 4 at horizon 10 on a 7x6 maze, 3,233,968, 0.32 of the bound;
corrected on 18 December 2026, this line first said depth 4 at horizon 6, 0.16).

What `/world` took before and refuses now, four actions, horizon up to 10: depth 7 above horizon 3 on the
3x3 maze, above horizon 1 on the frog pond, and at any horizon on the 5x5, 7x6 and cue mazes; depth 6
above horizon 7, 6, 5, 5 and 2 on the frog pond, the 5x5, the 7x6, the cue maze and the 11x11 maze;
depth 5 above horizon 9, 8 and 5 on the 7x6, the cue maze and the 11x11 maze.

## 5. How long the largest allowed settings take

### 5.1 At the load of the calibration (load reference 56 to 176 ms)

From 2.2, whole steps:

| setting | step_work / bound | step 1, step 2 (ms) | load reference |
|---|---|---|---|
| 11x11, depth 5, horizon 5 (the L2 example's size, the heaviest that ships) | 0.98 | 9,883, 8,761 | 92/86 |
| the same, two more runs | 0.98 | 13,829, 11,428 and 11,615, 10,017 | 147/103 and 98/88 |
| 3x3, depth 7, horizon 3 | 0.96 | 7,284, 7,448 | 81/76 |
| 3x3, depth 6, horizon 10 | 0.91 | 4,263, 5,124 | 56/81 |
| 11x11, depth 6, horizon 1 | 0.64 | 6,602, 7,416 | 89/107 |

One planning call for the heaviest shipped model took 6.1 to 7.7 s in those hours (2.1). The 7x6 maze at
depth 5 and horizon 10, which is now refused (1.16 of the bound), took 10,428 and 10,751 ms.

### 5.2 At the load of the last hours (load reference 154 to 641 ms)

After the bound was implemented, the largest settings it allows were timed again. By then the machine was
two to eight times slower than during the calibration. Whole steps and one cold planning call,
milliseconds; the three reference values were taken before the steps, after them, and after the planning
call.

| setting | step_work / bound | step 1, step 2 | planning call | load reference |
|---|---|---|---|---|
| L2 example on the 11x11 maze (depth 5, horizon 5) | 0.98 | not finished at 45,012 (the caller's limit), 39,200 | 27,818 | 346/641/154 |
| 3x3, depth 7, horizon 3 | 0.96 | 23,321, 24,815 | 5,181 | 225/323/164 |
| 11x11, depth 4, horizon 10 | 0.93 | 34,505, 33,814 | 30,325 | 233/270/267 |
| 11x11, depth 6, horizon 2 | 0.94 | 31,723, 33,532 | 7,576 | 335/259/206 |
| 3x3, depth 6, horizon 10 | 0.91 | 16,932, 20,405 | 22,141 | 196/337/190 |
| 7x6, depth 5, horizon 9 | 0.99 | 34,595, 34,668 | 26,955 | 182/317/282 |
| 5x3 frog pond, depth 6, horizon 7 | 0.79 | 22,512, 28,225 | 18,561 | 372/396/215 |
| 11x11, depth 3, horizon 20 | 0.55 | 22,936, 25,313 | 23,844 | 326/504/189 |
| L2 example on the 11x11 maze, again | 0.98 | 34,839, 37,779 | 25,831 | 197/246/250 |

(The step budget was raised from 28 s to 43 s for these runs, so that a long step is timed instead of
cut off. With the shipped 28 s budget every step above 28 s in this table ends as "did not finish
within 28 s".)

What this shows:

- No allowed setting took longer than the heaviest shipped model did in the same period. That is what the
  bound was built to do, and it held at both loads.
- **The ten-second goal is not met at this load, and lowering the bound cannot meet it.** The L2 example
  on the 11x11 maze ships, and it took 35 to 39 s per step here (8.8 to 13.8 s in the first hours). A bound
  that keeps every step under about ten seconds at this load would have to refuse that example, and at
  the worst moment (a load reference of 1,049 ms) most of what ships. The bound was not lowered and
  nothing that ships is refused. Whether to accept that, to change what the L2 example or the 11x11 maze
  offers, or to make a step cheaper is for the owner to decide.
- At the load of the first hours the goal is met narrowly for the planning call (6.1 to 7.7 s for the
  heaviest allowed model) and only roughly for the whole step (8.8 to 13.8 s).
- Two attempts to time the beam planner, a dense transition matrix and a uniform prior ran into the high
  load and gave no usable numbers. They are listed in section 6 as not covered.

## 6. What the bound does not cover

- **A slower or busier machine.** The estimate counts work. It knows nothing of the machine. Section 5
  shows the same models taking three to four times longer a few hours after they were calibrated. The 28 s
  step budget remains the only limit on time itself.
- **The Bird Meadow, birdsong and cue-task models.** Their builders call `check_model_budget!/4` alone, as
  before, and accept exactly what they accepted. Their sizes are fixed by their pages, not by a visitor.
  The estimate would not fit them anyway: it was fitted to maze models with 640 observations and sparse
  transitions. An older bird model (1,344 states, 36 plans, horizon 2) was reported at 24 to 28 s per
  decision; the maze formula gives it a small number.
- **A beam search.** `SophisticatedPlan` with `tree_policy: "beam"` keeps its old guard (the memory cap
  on `beam_width` chains). Its work grows with `horizon * beam_width * n_actions`; the block allows a
  width of 64 at horizon 20. The one number there is: the L3 example (width 8, horizon 10) on the 11x11
  maze took 2,984 and 2,546 ms per step (without the event log). *Covered since 18 December 2026:
  section 8.*
- **The exhaustive planner's own timing.** The bound is applied to it by the same formula because it
  makes the same planning call, on top of a Perceive over the model's own policies. It was not timed.
- **A dense transition matrix.** The Builder's transition block can replace the maze's B with a uniform or
  a custom matrix. Each step then costs `n_states^2`, not about `n_states`. The check runs before the
  spec compiler applies that block and does not see it.
- **Look-ahead, learning and the upper level.** The look-ahead (0 to 200 steps) costs the same for every
  policy and was small in the measurements (it is in all rows of 2.2 at 30). The Dirichlet learner actions
  and the two-level agent's upper level are not in the estimate; the L5 example on the 11x11 maze took
  1,380 and 1,215 ms per step (without the event log).
- **Several agents or visitors at once.** One step uses about one core.
- **Shapes that were not measured.** The fit used three mazes, four actions and horizons up to 10. Horizons
  of 11 to 20, two or three actions, and the 5x3, 5x5 and cue mazes are extrapolations by the formula.

## 7. Tests

- `apps/agent_plane/test/regressions/issue_91_step_work_test.exs`: the 16,384-policy, horizon-10 setting
  is refused and the message names values that are then built; the largest settings on the 11x11 maze are
  built and the next ones refused; the memory caps come first with their old messages; what ships fits;
  the formula term by term; the exhaustive planner; the Meadow builder is not asked.
- `apps/workbench_web/test/regressions/issue_91_step_work_pages_test.exs`: `/world` and `/run` show the
  refusal, stay alive and start nothing, then build the setting the message names; the spec compiler
  returns the same sentence; every example compiles on every maze it compiled on.
- `apps/workbench_web/test/regressions/l5_t_off_digests_test.exs` passes unchanged: no example model
  changed.
- `issue_42_test.exs` no longer calls 4^7 a legitimate depth; `issue_91_policy_budget_test.exs` no longer
  builds depth 7 at horizon 7 and no longer asserts a time.
- No test asserts a wall-clock time. The times in this note are not reproduced by any test.

## 8. The beam planner (added 18 December 2026)

Branch `wip/fix-small`, on master `4107dce`. Same machine and software as above. The measurements were
taken and the change was written by an AI agent; no person has reviewed either.

### 8.1 What was found

The beam branch of `SophisticatedPlan` kept only the memory cap (section 6). The Builder's
`sophisticated_planner` block allows a beam width of 1 to 64 and a horizon of 1 to 20. On the 11x11 maze
a width of 64 at horizon 20 took 35.5 and 41.9 s per decision, against 10.3 and 11.1 s for a decision of
the L2 example (the heaviest model that ships) timed just before it: 3.6 times as long.

### 8.2 The estimate

`BundleBuilder.beam_work(n_actions, beam_width, horizon, n_states)`, in the units of `step_work/4`:

    extended = sum over tau = 1..horizon of min(n_actions^(tau - 1), beam_width) * n_actions
    kept     = min(beam_width, n_actions^horizon)
    distinct = sum over tau = 1..horizon of min(n_actions^tau, kept)

    6 * kept + kept^2 / 45 + 6 * kept * (horizon + 1) * n_states
    + 32 * distinct * n_states
    + 80 * extended * n_states

- `extended` counts the prefixes the search extends: at most `beam_width` of them, each by every action,
  at every step. Each extension rolls a belief one step, scores its expected free energy and its
  cost-to-go, and every one of those calls is an instrumented span.
- The first three lines are `step_work/4`'s price of the planning call over the `kept` policies.
- It grows with `beam_width * horizon` (linearly in the horizon once the beam is full), not with the
  `n_actions^horizon` policies an exhaustive search plans over.
- The weight 80 was measured, not derived. Priced at 32 per state like a distinct predicted belief, the
  estimate was 1.6 to 1.9 times too low (8.3). For every one of the 12 beam decisions timed, 80 puts the
  estimate at or above the measurement, expressed in the L2 example's units (measured / L2 times
  9,771,397), and never above twice it (1.02 to 1.61).

### 8.3 Measurements

One decision: `Perceive`, the planner and `Act` through `ActiveInferenceAgent.cmd/2`, in process (no
Episode, no event log), from the start tile, two consecutive decisions; the bundle and planner parameters
compiled by `SpecCompiler` from the L3 example with the width and horizon changed, look-ahead 30, four
actions. The model block was depth 1, horizon 1, except in the L3 rows (depth 4, horizon 4). Before each
row the L2 example's decision on the 11x11 maze was timed the same way. Load reference as in section 2.
Milliseconds. "Estimate / bound" is the estimate of 8.2 plus the model's `step_work/4` (8.4), over
10,000,000.

| run | maze (states) | width | horizon | decisions | load ref | L2 decisions beside it | measured / L2 | estimate / bound | refused now |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 11x11 (121), L3 model | 8 | 10 | 3,425, 3,734 | 103/95 | 17,396, 10,792 | 0.25 | 0.53 | no |
| 1 | 11x11 (121) | 8 | 10 | 2,916, 2,710 | 153/65 | 14,479, 14,465 | 0.19 | 0.31 | no |
| 1 | 11x11 (121) | 16 | 10 | 5,917, 5,972 | 82/89 | 11,492, 11,409 | 0.52 | 0.59 | no |
| 1 | 11x11 (121) | 32 | 10 | 9,808, 8,575 | 86/71 | 11,277, 11,438 | 0.81 | 1.08 | yes |
| 1 | 11x11 (121) | 64 | 10 | 19,967, 19,087 | 91/71 | 10,705, 11,111 | 1.79 | 2.08 | yes |
| 1 | 11x11 (121) | 16 | 20 | 11,957, 11,764 | 79/74 | 11,215, 11,929 | 1.02 | 1.28 | yes |
| 1 | 11x11 (121) | 64 | 20 | 35,509, 41,864 | 86/75 | 10,340, 11,094 | 3.61 | 4.85 | yes |
| 2 | 11x11 (121) | 64 | 6 | 9,285, 11,883 | 96/78 | 15,309, 10,794 | 0.81 | 0.97 | no |
| 2 | 11x11 (121) | 32 | 10 | 21,153, 18,565 | 128/130 | 14,877, 21,692 | 1.09 | 1.08 | yes |
| 2 | 11x11 (121) | 16 | 17 | 12,441, 12,274 | 102/133 | 16,927, 14,928 | 0.78 | 1.07 | yes |
| 2 | 11x11 (121) | 8 | 20 | 10,469, 10,846 | 161/184 | 22,091, 21,090 | 0.49 | 0.65 | no |
| 2 | 11x11 (121), L3 model | 8 | 10 | 5,750, 3,775 | 118/97 | 21,549, 20,198 | 0.23 | 0.53 | no |
| 2 | 3x3 (9) | 64 | 20 | 2,220, 3,547 | 62/139 | 10,496, 9,896 | 0.28 | 0.36 | no |
| 2 | cue maze (50) | 64 | 12 | 11,531, 11,873 | 113/63 | 15,229, 14,292 | 0.79 | 1.09 | yes |

Run 1 was taken with the weight at 32, run 2 with a trial weight of 70 (its rows were the largest
settings 70 allowed); the column "estimate / bound" is at the final 80. The two runs of width 32 at
horizon 10 differ by a third (0.81 and 1.09 of L2): the load rose during the second. With 70 that
setting was allowed, and its second run took longer than the L2 decision beside it, so the weight was
raised to 80, which covers both runs.

### 8.4 The bound

`BundleBuilder.check_beam_work!(actions, beam_width, horizon, n_states, perceive_work)` refuses with an
`ArgumentError` when `beam_work/4 + perceive_work` exceeds `max_step_work/0`, the same 10,000,000 as a
maze model. `perceive_work` is the bundle's own `step_work/4`: every step perceives with the model's own
policies before the beam plans, and `step_work/4` (which also prices a plan over them) is an upper bound
for that. So a beam decision is held to the budget a whole maze decision is held to, and the heaviest
model that ships stays the heaviest decision. The message names the largest width that fits at the
horizon and the largest horizon that fits at the width, for example (the 11x11 maze, a one-step model):

    planning work for a beam of width 64 over horizon 20 on 121 states plus the Perceive of the model's
    own policies is about 4.8 times what one decision may cost (a budget of about 10 s per decision on
    the machine it was measured on). Lower beam_width to 12 or less, or horizon to 6 or less. A smaller
    model, a smaller maze or fewer actions also lowers it.

It is checked where the exhaustive branch is checked: `SophisticatedPlan.check_work/2` (now public), at
every call, after the memory cap (its message is unchanged) and before any search. The spec compiler does
not check planner parameters, so the Builder, Labs and Studio show the refusal as the first step's error
("SophisticatedPlan: planning work for a beam ..."), and the world does not move.

### 8.5 What is still allowed

The largest horizon (up to 20) at each width, four actions, a one-step model:

| maze | states | width 8 | width 16 | width 32 | width 64 |
|---|---|---|---|---|---|
| 3x3 tiny open goal | 9 | 20 | 20 | 20 | 20 |
| 5x3 frog pond | 15 | 20 | 20 | 20 | 20 |
| 5x5 corridor turns | 25 | 20 | 20 | 20 | 19 |
| 7x6 forked paths, deceptive dead end | 42 | 20 | 20 | 20 | 12 |
| 5x5 cue maze (two contexts) | 50 | 20 | 20 | 19 | 11 |
| 11x11 hierarchical maze | 121 | 20 | 15 | 9 | 6 |

Everything that ships is inside, its model's Perceive included: the L3 example on every maze it compiles
on (the most is 0.53 of the bound, on the 11x11 maze) and the five runnable beam recipes (the most is
`sophisticated-plan-tree-search`, a depth-4, horizon-10 model and a beam of width 8 over horizon 10 on a
7x6 maze, 0.43). Every beam setting timed that the bound allows took less time than the L2 decision
beside it: 0.19 to 0.81 of it (8.3).

### 8.6 What it does not cover

- **The exhaustive branch's Perceive.** The exhaustive branch still bounds only its own planning call
  (section 6). A model near the bound with an exhaustive search near the bound can come to about twice
  the heaviest shipped decision. Counting the model's `step_work/4` there too is the same one line as in
  the beam branch; it was not changed here.
- **The load.** Each row is one pair of decisions. The same setting measured 0.81 and 1.09 of L2 a few
  minutes apart. The weight covers every row measured; a busier moment can still put an allowed setting
  above the L2 decision beside it. The 28 s step budget stays the only limit on time itself.
- **The model's Perceive is over-counted.** `step_work/4` prices a plan over the model's policies that a
  beam step does not make: for the L3 example the estimate is 0.53 of the bound and it measured 0.23 and
  0.25 of L2. That refuses some combinations of a large model and a beam that would be fast enough.
- **Shapes that were not measured.** Two or three actions, a dense transition matrix, the mean-field
  inference path, look-ahead other than 30 (the cost-to-go table grows with horizon plus look-ahead, up to
  220 steps) and the frog pond and 5x5 mazes are extrapolations by the formula.

### 8.7 Tests

- `apps/agent_plane/test/regressions/issue_91_beam_work_test.exs`: the formula term by term; linear in
  the horizon; the Builder's largest beam refused with the numbers that then fit; the largest horizon per
  width on every maze; the model's Perceive counted; what ships fits; `SophisticatedPlan` refuses before
  any work and still plans a beam it always took.
- `apps/workbench_web/test/regressions/issue_91_beam_pages_test.exs`: every example and recipe with a
  sophisticated planner fits as compiled; an Episode with an over-budget beam returns the refusal as the
  step's error and does not move.
- `issue_91_step_work_test.exs`: its comment named depth 4 at horizon 6 as the cookbook's largest model;
  it is depth 4 at horizon 10 on the 7x6 maze (asserted, 3,233,968 = 0.32 of the bound). Section 4 is
  corrected the same way.
- No test asserts a wall-clock time.
