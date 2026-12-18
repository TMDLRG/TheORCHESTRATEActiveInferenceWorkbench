# L5: a two-level agent whose upper level sets the lower level's preferences

**Status: built and run. On 18 December 2026 the experiment passed W1, W2 and W3 (section 8.5).** Sections 1
to 6 are the packet sent to review, written before any code or run of this model; section 7 records the
review and the build; section 8 records the results next to their gates. Written after the run: this line,
sections 8.5, 8.6 and 8.7, and the three pointers to 8.6 in 7.7 (item 12) and 8.2.

Owner's decision, 17 December 2026: build a working two-level example. The first design (#65 Option A,
`audit-65-l5-relabel.md`) was rejected because its coupling rewrote the base likelihood A. This one answers
the seven conditions set for coming back (section 5). Reviewers are AI agents; no person has reviewed this.

**Math object:** the lower level's C (over one new observed outcome, the region), set by the upper level's
posterior prediction of that outcome; and the upper level's E, a prior over plans that leaves out exits the
region does not have. F, G, precisions and learning are unchanged; no term is added.
**Intended effect:** an agent whose tile plans are 3 moves deep reaches a goal 16 moves away, because the upper
level's region plan sets which region it prefers next.
**No-go:** W1, W2 or W3 fails, T-clone fails, or the lower A, B or D changes when the upper level acts, or
any tile belief changes by more than 1e-12.

**Revision 2** (17 December 2026): makes the Math-Breaker's ten changes; section 7 lists them.

## 1. What is wrong now

- Labs and Studio run L5 as one flat agent (121 tiles, depth 3). It reaches the goal because `lookahead: 30`
  values 30 steps beyond each plan; there is no upper level.
- The library's `select_sector/2` moves the base model's goal tile, which changes A: what the agent believes
  it will see, not what it prefers.
- `Worlds.sectors_for/1` cuts the maze into four quadrants. They are not connected regions: from (7,5), in
  the goal's quadrant, the goal cannot be reached without leaving that quadrant.

## 2. The model

**Regions.** `WorldPlane.Regions.partition/2` cuts any maze into connected groups of at most 3 open tiles
(breadth-first from the lowest free tile index; no use of start or goal). From any tile of a region every
neighbouring region is at most 3 steps away. The world can report the region the agent stands in, as a new
optional observation channel `:region` (think of coloured floors). Only L5 asks for it.

```
LOWER LEVEL  (tiles; one step = one move)
  s      tile
  o      (wall signature, goal bit, hit bit, region): 64 x R outcomes
  A      for_maze's A summed over the cue and start bits, times P(region outcome | tile) = 0.95 on the tile's
         own region, the rest spread evenly
  B, D   for_maze's, unchanged
  C      logit = for_maze's goal / hit logit  +  ln m(region);   m = the upper level's message
  plans  depth 3 (64), lookahead 0

UPPER LEVEL  (regions; one step = until the most probable region changes, at most 3 moves)
  S      region
  Q(S)   the lower level's current tile belief summed by region. S is a function of s, so this IS the exact
         posterior over S. The upper step receives NO observation, so nothing is counted twice and its F is
         the same for every plan
  B_U    actions :stay and :exit_0..:exit_(N-1), N = the most neighbours any region has; exit_i goes to the
         region's i-th neighbour (0.9, else stays)
  E_U    prior over plans: sum_S Q(S) p(plan | S), with p(plan | S) uniform over :stay and the exits S has. An
         exit the region does not have is not an option (E = 0), so spare exit slots cannot change anything
  A_U    the lower level's region likelihood (0.95), so both levels predict the same outcome
  C_U    preference strength 4 on the goal's region
  plans  depth 1, lookahead = number of regions (the engine's own cost_to_go)

TEMPERATURE  1 for both levels, fixed here (the engine's default is 2; today's flat example keeps it)
START        D must be one tile. With Q(S) spread, exit_i means different places in different regions and m
             would depend on how exits are numbered, so a spread-out D is refused with a clear error
CERTAINTY    the upper step runs only while the largest entry of Q(S) is at least 0.99. Below that the action
             refuses, with a typed error, in every run mode; averaging over regions is not built
ONE REGION   m = 1, A_U = 1: the lower level runs alone
LOWER E      nil (flat). The world's region report is exact; the model treats it as right 95% of the time

WHAT KIND OF HIERARCHY. State is inferred once, at the tile level. The region is a fixed function of the tile,
so the belief over regions is the tile belief summed by region; the upper level infers nothing of its own.
What is two-level is the planning: one tile-level generative model, plus an assumed region-level transition
model over a coarse-graining of the same state. This is not the deep temporal model of Friston et al. (2017).
There each level infers its own states, the higher level sets the lower level's starting state, and the lower
level's result is evidence for the higher. Here the only link downward is a preference and the only link
upward is a sum.

MESSAGE DOWN  m(o) = sum_S' A_U[o | S'] sum_pi Q(pi) (B_U[pi] Q(S))[S']
  the region the upper level predicts one of its steps from now, averaged over its policy posterior
```

C = ln p0(goal, hit) + ln m(region) is a normalised product prior over outcomes, whose region part is the upper
level's prediction. `m` predicts one upper step ahead and is applied unchanged at all three lower plan steps:
an approximation, and the engineering part of this design. It is bounded: at most 2.17 nats between the next
and the current region, however strong the goal preference. Both levels use the engine's existing F, G and policy posterior;
**no term is added**. The upper level updates on the first tick, whenever the most probable region has changed
since its last update, and at the latest 3 ticks after it; `m` is held in between. One Jido
agent carries both levels: action `AgentPlane.Actions.HierarchicalPlan` runs the upper step when due, then runs
`Plan` with C = bundle C + ln m. `m` is never written to the bundle: it lives in one agent field, `upper`, which
a new agent, a reset and a new episode all clear. All three run modes send it like `SophisticatedPlan`.

**Build contract** (Architect, 7.3).

- *When:* an edge runs from `meta_agent.preference` to the `preference` port of a wired `sub_agent`. Every other
  spec compiles as before. The action follows the bundle, not the spec: a two-level bundle always plans with
  `HierarchicalPlan`, in every run mode and in `Step`.
- *Index:* `o = base * R + region`, `base` = the 64 wall / goal / hit codes. Breadth-first order N, S, E, W;
  region ids by discovery; neighbours by ascending id; exits `:exit_0` to `:exit_7` (3 tiles have at most 8
  neighbours). A wall tile has no region: its region column is uniform. Q(S) sums the open tiles, normalised.
- *Certainty:* the 0.99 refusal lives in `HierarchicalPlan` itself, as a `Jido.Error` validation error with a
  sentence, in pure, supervised and attached runs.
- *Settings:* `preference_strength` sets both the lower goal logit and C_U. Inference path fixed to the exact
  one. The stored `lookahead: 30` of old copies is ignored. Refused with a sentence: learners, other archetypes
  or planners, a wired `plan` block, epistemic settings, C or precision overrides, custom A or B, a start that
  is not one open tile, a reduced move set, a cue maze, more than one upper block, more than 1,000,000 entries
  in A.
- *Region channel:* optional; added only for a two-level spec, on every start path. A missing region is an
  error, never region 0.
- *Removed:* `SectorModel`, `select_sector/2`, the `:sectors` options and `Worlds.sectors_for/1` (nothing but
  tests and text used them). `Hierarchical.new/1`, `switch_context/2` and `tick/1` stay.

## 3. Construction gates (tests; fixed now)

**No preview of the experiment.** Multi-step construction tests run on `corridor_turns` (and `tiny_open_goal`
for one region) or replay a scripted action list; none prints or asserts arrival. On `hierarchical_maze`,
`forked_paths` and `deceptive_dead_end` only single decisions from set beliefs are tested before the experiment
(T-near, T-message, T-hop, T-slots, T-index). T-attach checks acceptance without stepping. Nobody runs L5 in
Labs or Studio on those mazes before the experiment. T-certain and T-sum are asserted inside the experiment
harness on every run of every arm.

Behavioural:

- **T-near.** In every maze of `Worlds.all/0` without a hidden context, run through `HierarchicalPlan`: arrive
  (certain belief) on each tile next to the goal from each neighbouring region, carrying the `m` held there, 0, 1
  and 2 ticks after its last update. P(step onto the goal) is at least its value with the upper level off, less
  0.01. (With a fixed clock the review found 0.077 against 0.989.)
- **T-message.** `m` is a distribution; with Q(S) certain and the goal region two or more hops away, its mode
  is a neighbour on a shortest region path, not the goal's region.
- **T-hop** (condition 7). From the start, a message that names only the goal's region leaves the lower plan
  posterior equal to the one with the upper level off, within 1e-9: intermediate regions are needed.
- **T-certain.** The largest entry of Q(S) is at least 0.99 at every upper step of every experiment run; and, as
  a unit test, a tile belief split between two regions makes `HierarchicalPlan` return the typed refusal.
- **T-slots.** Adding empty exit slots leaves `m` unchanged within 1e-12.
- **T-clone (a ship gate).** (a) For a set tile belief and a set non-uniform `m`, the lower plan posterior from
  `HierarchicalPlan` equals, within 1e-12, that of the stock `Plan` on a copy of the bundle whose C is
  `bundle C + ln m`. (b) Adding a fifth lower action whose B equals `:move_north`'s leaves every ratio between
  plans that do not use it unchanged within 1e-12. (c) With Q(S) a point mass, E_U is exactly uniform over
  `:stay` and the exits that region has, and adding an exit slot whose B_U column equals an existing exit's
  leaves every ratio between the other upper plans unchanged within 1e-12. E_U says which exits exist; it is
  not a preference among them.
- **T-f** (condition 6). Replaying one action and observation sequence with the upper level on and off gives
  the same tile beliefs at every step, within 1e-12.
- **T-off.** Every other example spec compiles to master's bundle on all seven mazes (digests recorded before any
  code). L5 without its upper block, with `lookahead: 30`, still gives master's two digests (model and run).
- **T-episode.** A second episode updates `m` on its first tick; after `reset` and in a new agent `upper` is nil.
- **T-attach.** Studio accepts a two-level agent in its own maze and refuses one built for another maze.
- **T-modes.** Pure, supervised and attached runs give the same actions under `:argmax`, and each ran an upper
  step. (A new episode changes the sampling seed, so sampled runs would differ.)

Construction checks:

- **T-e** (condition 4). The whole bundle, A, B, D and C, is bit-identical before and after `HierarchicalPlan`.
- **T-index.** A summed over regions is `for_maze`'s collapsed A; summed over the base it is the region
  likelihood; the engine's own packet on every open tile of every maze without a cue encodes to that tile's
  region; B_U puts 0.9 on the region's i-th neighbour for `exit_i`.
- **T-sum.** The upper belief after its step equals the tile belief summed by region, within 1e-12, and its F
  is equal across plans, at every upper step of a run.
- **T-uniform.** With a uniform `m` the lower plan posterior equals the one with no region preference (1e-12).
- **T-regions.** Every maze in `Worlds.all/0` and 50 seeded random mazes (wall density 0, 0.2, 0.3): regions
  are connected, hold 1 to 3 open tiles, cover all open tiles; every neighbour has an exit slot and is within
  3 steps of every tile. `tiny_open_goal` (one region) compiles and runs.

## 4. Experiment (fixed before any multi-step run)

World: `hierarchical_maze` (11x11; shortest path 16 moves, 5 or more regions from start to goal, so the upper
level's prediction must name intermediate regions). Sampled actions, 60 moves at most.

| Arm | Lower level | Upper level | Seeds |
|---|---|---|---|
| **H** | as section 2 | as section 2 | 2001 to 2200 (200) |
| **F0** | the same | off: `m` uniform | 2001 to 2060 (60) |
| **R** | the same | as H, but at each upper step the entries of `m` for the most likely next region and for a uniformly random neighbour of the current region are swapped | 2001 to 2060 (60) |
| **FL** | today's flat example (`lookahead: 30`, temperature 2) | none | 2001 to 2100 (100) |
| **FL1** | the same at temperature 1, as H | none | 2001 to 2100 (100) |

"Most likely next" is the neighbour with the largest entry of `m`; ties go to the lowest region id. After the
swap the largest neighbour entry sits on a uniformly drawn neighbour, so R is "a uniformly random next region";
it may draw the right one (with two neighbours, half the time); with one neighbour `m` is unchanged. R's draws
have their own seeded stream. All arms share the planner seed.

**The harness tests what ships.** H's bundle is the one compiled from the L5 example spec, asserted by digest.
H, F0 and R are asserted to share that bundle and the first-tick tile belief, and to differ only in the
`:message` parameter.

**Outcome.** Reached: the world engine reports the terminal state after at most 60 applied actions; the 60th
counts. A blocked move is a move. Moves used: actions applied (60 if not reached). The report gives the share
reached with a 95% interval, and the median and mean moves of the runs that reached; a mean that includes the
60s is labelled so. A run in which any call raises, or T-certain or T-sum fails, makes the experiment invalid:
no verdict is printed, the cause is recorded and fixed, and the whole experiment is rerun with the same seeds;
the invalid attempt is reported.

- **W1**: H reaches the goal in 180 of 200 runs or more.
- **W2**: success(H) - success(F0) >= 0.30 (exactly 0.30 passes).
- **W3**: success(H) - success(R) >= 0.30.

W2 and W3 are differences of two independent proportions (every run starts on the same tile, so seeds do not
pair runs); no p-value. With 60 seeds the worst-case standard error of the difference is 0.068, so the gate is
decided reliably when the true difference is outside 0.30 +- 0.14.

**What it can see.** Scripted walkers on this maze: one that moves at random until the goal is 2 tiles away
reaches it within 60 moves in 2 to 4% of runs; one steered to a uniformly random neighbouring region (arm R's
rule) in 4 to 15%; one that steps toward the right region 60% of the time or more in 97 to 100%. So the budget
(3.75 times the shortest path) separates steering from wandering. W1 is a threshold on a count, not a test: a
true rate of 0.85 passes 2.5% of the time, 0.90 passes 56%, 0.92 passes 88%, 0.95 passes 99.9%. W2 follows from
W1 unless F0 reaches the goal in more than 60% of runs. Single decisions give mean P(step on a shortest path)
0.76 for H against 0.37 for F0 in the reviewer's separate version, so a pass is expected: the experiment mainly
tests that nothing breaks over a whole run.

**Reported, deciding nothing.** How often an upper step reached the region `m` named (counted at the next upper
update; the last step of a run is not counted), beside the assumed 0.9; success and moves of FL and FL1; time
per move of H and FL; moves of H against the shortest path. Arms H, F0 and R on `forked_paths` and
`deceptive_dead_end`, 50 seeds, with success at the same multiple of the shortest path (26 and 30 moves) beside
the 60-move figure and the words "at 60 moves a random walker reaches the goal in about half the runs here".

**Trace**, one row per step: arm, seed, step, tile before and after (from the world), action, blocked or not,
goal and hit bits and region as delivered, the four first-action probabilities, the most probable region and
its Q(S), whether an upper step ran and ticks since the last one, Q(pi) of the upper level, the full `m`, and
for arm R the neighbour drawn. A separate script recomputes success, moves, the upper-step success rate and W1
to W3 from the trace alone. Section 8 records agreement or where it fails.

**Freeze, debug rule and receipt.** Before the first multi-step run the harness prints, and writes beside the
trace, the UTC time, base commit, `git status --porcelain`, and the SHA-256 (carriage returns removed) of this
packet and of every file the run loads (`HierarchicalPlan`, `Regions`, the two-level builder and its adapter, `Plan`, `Perceive`, `Act`, `discrete_time.ex`, `math.ex`, the engine, the observation encoder, `worlds.ex`, the spec compiler, the harness and the recompute script). It prints them again at the end and fails if any changed. The
owner is asked once, before the run, whether the frozen state may be committed and pushed. If yes, that commit
is the freeze. If no, section 8 says "The freeze is self-recorded, not independent proof." Before the freeze
the harness is debugged only with scripted walkers and the single-decision and `corridor_turns` tests of section 3. Only full scale prints a verdict. The run is started detached with
output to a log; section 8 quotes the log, the command, versions, schedulers, wall time, trace hash and the
edge-case counts. Any raise aborts the whole experiment: nothing is printed before all runs finish, the rerun
uses the same seeds, and the aborted attempt is reported.

Cost at 13 workers, roughly: 12,000 two-level steps, 0.45 to 0.6 h, plus 0.15 h for the flat arms and small mazes.

**What may be said, for every result (first match).**

| Result | Sentence |
|---|---|
| Invalid | "The test could not tell whether the upper level makes a difference." |
| W1, W2, W3 pass | "On the 11x11 maze, within 60 moves, 200 runs: one agent whose model has two levels. The upper level covers regions of the maze: it scores plans over regions and predicts which region comes next. The lower level covers tiles: it takes that prediction as its preference for the region it will see next, and makes the moves. With the upper level, plans of 3 moves reached the goal in N% of runs; without it, M%; with a random next region, R%." |
| W1 fails | "The two-level agent reached the goal in N% of runs within 60 moves, below the 90% set beforehand." |
| W1 passes, W2 fails | "With 3-move plans the agent reached the goal in N% of runs, and in M% without the upper level: the upper level was not shown to raise that by the 30 points set beforehand." |
| W1 and W2 pass, W3 fails | "With the upper level the agent reached the goal more often (N% against M%), but a random next region did nearly as well (R%): which region the upper level predicted was not shown to matter." |

In every row but the second, L5 keeps its present flat model and labels, and section 8 reports all the arms'
figures.

## 5. The seven conditions

| Condition (audit-65 merge) | Answer |
|---|---|
| 1. Lower A and B fixed to the world | Yes; the world reports `:region`, and A describes that report. T-e |
| 2. Coupling through C or D, reviewed on its own | Through C; this packet |
| 3. Take the next hop | B_U moves one region; `m` is that one-step prediction. T-message |
| 4. Upward message counted once | Exact coarse-graining of the lower posterior; the upper step gets no observation. T-sum |
| 5. A, B bit-identical across an upper step | T-e (the whole bundle) |
| 6. Belief on the goal tile no worse | T-f |
| 7. A world where an intermediate region is best | Section 4's maze; T-hop |

## 6. What may be said if it passes, and known limits

- The sentence of section 4's table, and no stronger one.
- Always with: "A flat agent that looks 30 moves ahead reached the goal in FL1% of runs at the same temperature
  (today's example, at temperature 2: FL%)." The words "it reaches the goal too" print only if FL1 meets W1's
  90%. A two-level agent is **not** claimed to be better than that, only to need no deep look-ahead at the tile
  level.
- "State is inferred once, at the tile level. The region is a fixed function of the tile, so the belief over
  regions is the tile belief summed by region; the upper level infers nothing of its own. What is two-level is
  the planning. This is not the deep temporal model of Friston et al. (2017). There each level infers its own
  states, the higher level sets the lower level's starting state, and the lower level's result is evidence for
  the higher. Here the only link downward is a preference and the only link upward is a sum." (Also in the
  `HierarchicalPlan` module doc.)
- "The agent is defined only while it is at least 0.99 sure which region it is in. Below that the upper step is
  refused with an error; averaging over regions is not built."
- "The model treats the maze's region report as right 95% of the time, although the report is exact. The 0.95
  keeps the preference finite." 
- "The partition is given, not learned, and the maze reports which region the agent is in. The region map is
  built into the upper level of the model, as the walls are built into the lower level."
- "The upper level's model gives each exit a 0.9 chance of succeeding. That figure is fixed; the real rate is
  measured and reported, not learned."
- "The upper level's route comes from looking ahead over the whole region map, which it is given; its own plans
  are one step deep." A fixed next-region table would do as well on a known map. What is shown is a working
  coupling between two levels, not a new ability.
- "The experiment cannot tell an upper level that computes its prediction from one that reads it from a table;
  only that which region it predicts matters."
- "There is no need that empties or fills. The goal preference is given (strength 4). The next-region
  preference is the upper level's prediction, used as a preference. Neither is a drive, and nothing in the
  agent runs low or is satisfied."
- "One agent. One tile-level generative model, plus an assumed region-level transition model over a
  coarse-graining of the same state, inside one Jido agent, run by one action. The
  upper level receives no observation and sends no action to the maze, and no signal passes between the
  levels. It is not a second agent."

**What learners see, if W1, W2 and W3 pass** (otherwise L5 keeps its present labels). Type ids stay, for saved
specs.

- `meta_agent`, shown as "upper level": "The upper level of one agent's two-level model: regions of the maze. It
  is not a separate agent: it receives no observation and sends no action to the maze. Its belief over regions
  is the lower level's belief over tiles, summed by region. It scores plans over regions and passes down its
  prediction of the next region."
- `sub_agent`, shown as "lower level": "The lower level of the same agent: tiles, walls and moves. This is the
  level that observes the maze and acts. Wired to the upper block, it takes the upper level's prediction of the
  next region as a preference, added to its preference for the goal. Unwired, it runs alone as one flat agent."
- Ports: upper out "prediction of the next region (the lower level's preference)"; lower in "preference for the
  next region (the upper level's prediction)"; upper in `obs` "obs (not used: the upper level receives no
  observation)". Palette group "Two-level model".
- Catalogue: name "Two-level agent"; tagline "One agent, two levels of one model: the region level's prediction
  becomes the tile level's preference."; teaches "Two-level planning by active inference inside one agent: an upper level
  of the model over regions, a lower one over tiles. The upper level's prediction of the next region is used as
  the lower level's preference. Both levels run in one Jido action of one agent; no signal passes between
  them."; world note: the pass sentence, the flat-agent sentence, "The region map is given, not learned."
- Guide: "L5 Two-level agent — one agent whose model has two levels; the region level's prediction sets the tile
  level's preference for the next region." Labs and Studio: "Example — L5 Hierarchical (one agent, two levels)".
  Verification note: "The L5 example is one agent with a two-level model; it does not use CompositionRuntime."
- Every page, recipe and document that calls the L5 levels agents, or says they talk through signals, is
  corrected, and `docs_claims_test.exs` checks it. The same test fails on "deep temporal", "hierarchical
  inference" and "the upper level infers" anywhere L5 is described.

## 7. Review

### 7.1 Round 1, Math-Breaker, 17 December 2026: SIGN-WITH-CHANGES (10)

The coupling is sound: C only, a normalised prior, A independent of the upper level. Required and made here:
temperatures stated; stale message fixed by updating when the region changes (T-near); missing exits removed
through E (T-slots); T-f to within 1e-12; exit slots sized to the partition; the one-region case; the upper
step gets no observation (T-sum); the approximation named; arm R defined, T-hop added, construction checks
labelled; the claim limited.

### 7.2 Round 2, Math-Breaker, 17 December 2026: SIGN-WITH-CHANGES (7; made)

Every single-decision gate can pass in its separate version (T-near worst case -0.0038; T-message 0 failures in
2,322 cases; T-slots 0.0 in the engine). Changes: E named in the math object and defined per region; a
spread-out start refused, with T-certain; the belief tolerance in the no-go; T-near run through the real
update rule; arm FL1; arm R fully defined.

### 7.3 Systems Architect, 17 December 2026: SIGN-WITH-CHANGES (14)

Made in this text: the build contract in section 2, T-e, T-index, T-off, T-episode, T-attach, T-modes. To be
done in the build: both levels' equation events keep the agent's id; the arms run the same action through a
typed `:message` parameter; nothing under `active_inference_core/lib` changes; every page, recipe and document
that says L5 runs one level is corrected, and `CHANGELOG.md` says saved copies of L5 now run two levels.

### 7.4 RED Experimentalist, 17 December 2026: SIGN-WITH-CHANGES (10; made)

Section 4 is its text: no preview of the experiment by the construction tests, outcome and crash rules, what
the thresholds can and cannot tell apart, seeds per arm, the small mazes reported with their limit, a sentence
for every result, trace, independent recomputation, freeze and receipt, the harness tied to the compiled
example, arm R stated plainly.

### 7.5 Embodiment Designer, 17 December 2026: SIGN-WITH-CHANGES (6; made)

The coupling is a preference and is called one. Made: the two fence sentences in section 6, T-clone as a ship
gate, the result sentences reworded so the upper level is never given a mind of its own, the limits reworded,
and the text for every surface a learner sees, so that L5 reads as one agent with a two-level model.

### 7.6 Merge, AIF Core Theorist, 17 December 2026: SIGN-WITH-CHANGES

All four reviewers SIGN-WITH-CHANGES. Every new number sits in A, B, C or E; preferences never enter
perception (T-f), which is what the rejected Option A got wrong. Rulings: refusing a spread-out region belief is
acceptable theory as a stated restriction, with the refusal in the action itself; the construction is
legitimate under the name "two-level planning over one state at two scales", and must not be called
hierarchical inference or a deep temporal model; W1 to W3 are thresholds that must all pass, so there is
nothing to correct for, and no p-value or "significant" goes with them. Nearest published ideas, by the
reviewer's reading (to be checked against the papers before any citation goes on a page): higher levels
setting lower levels' preferred outcomes, stated in general terms (Pezzulo, Rigoli and Friston 2018), and
sub-goals handed down from a place-level route (de Tinguy et al. 2024). Its five text changes are made above.
Its ship-gate checklist (24 steps) is followed in order; section 8 records it.

### 7.7 Build record, 17 December 2026

Built to checklist steps 2 to 13 by the Systems Architect reviewer acting as builder, then read and re-run by
the proposer (section 8.2). Where the build departs from the text above, or from the Architect's 14 changes:

1. **The seed keeps `lookahead: 30`.** Change 4 of 7.3 said to remove it. The two-level compile ignores it (the
   lower level uses 0). It stays so that the design-only setting and arms FL and FL1 compile master's flat
   model from the same seed.
2. **C in the bundle is `ln p0(base)` alone.** Its exponential sums to R, not 1. It is a normalised log
   distribution only once `ln m` is added, which `HierarchicalPlan` does at every tick.
3. **One switch.** `WorldModels.Spec.TwoLevelRelease` holds `@mode` (`:two_level` or `:design_only`) and
   `@figures` (the measured shares; nil until the experiment has run, and the catalogue then says the figures
   are pending). The compiler and every learner-facing text read it. The tree is frozen at `:two_level`,
   because arm H needs it; that setting is merged only if W1, W2 and W3 pass.
4. **`:message` also takes `:uniform` and `%{swap_seed: n}`** (arms F0 and R). In every form the upper step
   runs on its schedule and is refused below 0.99; only what the lower level is given differs.
5. **The 0.99 check applies on ticks where an upper step is due**, not on ticks where `m` is held. The harness
   checks T-certain on every upper step, as section 3 says.
6. **The bound depends on the number of regions** (its limit is ln 9, about 2.197). "2.17" in section 2 is the
   18-region value; the test asserts the bound for each maze's own count.
7. **Three more single steps on the experiment mazes** than section 3's bracketed list: the bound, T-sum's
   single-step form and T-clone (c) each step the upper level alone, once, from a set belief. The lower level
   takes a decision there only in T-near and T-hop. No run.
8. **The arms' first-tick tile belief is compared within 1e-12, not bit for bit.** `Plan` reports the belief
   averaged over plans, so its last bits follow the plan posterior, which is what the arms differ in. Exact
   equality failed between H and F0 on `corridor_turns`. 1e-12 is T-f's tolerance.
9. **Error shapes.** The action returns `Jido.Error`. The builder raises `ArgumentError`, as `for_maze/1` does.
   The compiler returns `{:error, {:two_level_unsupported, reason}}` in its existing tuple style, worded by
   `SpecErrors`.
10. **T65b is the one test changed under "No preview".** It ran the seeded L5 for 30 steps on
    `hierarchical_maze`. It and T65a now use the example without its upper block (master's flat model). Their
    digests are unchanged and were not re-pinned.
11. **The frozen list is longer than section 4's**: it adds the agent, its prior, the flat builder, the
    adapter base, the strategy, `episode.ex`, `l5_result.ex`, `maze.ex`, the two contracts, the seed, the
    switch and `topology.ex`.
12. **Not done:** the canvas title in `composition_canvas.js` was not looked at in a browser; `ReadmeAI.MD`
    files and guide screenshots were not updated. (Done after the run; see 8.6.)
13. **The freeze receipt reads git's standard output only** (changed by the proposer before the freeze). The
    harness's own test failed once in the proposer's re-run: two receipts taken one after the other differed in
    "base commit", though HEAD had not moved (the reflog shows nothing). The receipt merged git's standard
    error into the value, so a stray warning would read as a moved commit. It now takes standard output alone,
    refuses a commit id that is not 40 hex digits, and names both ids when they differ. What git wrote that
    once is not known; it did not recur in eight tries.

## 8. Results

### 8.1 Construction gates (17 December 2026; `evidence/l5/single_decision_gates.txt`)

All pass. Figures as the build's tests print them, Elixir 1.20.4, OTP 29:

| Gate | Measured | Limit |
|---|---|---|
| T-near, worst P(on) - P(off), `hierarchical_maze` (18 cases) | -0.000036 | at least -0.01 |
| T-near, `frog_pond` (57 cases; the worst maze) | -0.003998 (0.97424 against 0.97823) | at least -0.01 |
| T-near, the other four mazes | between -0.0000004 and +0.000017 | at least -0.01 |
| T-hop, `hierarchical_maze` | 3.8e-15 | 1e-9 |
| T-slots | 0.0 | 1e-12 |
| T-clone (a), `corridor_turns` and `frog_pond` | 0.0 | 1e-12 |
| T-clone (b) | 8.9e-16 and 1.8e-15 | 1e-12 |
| T-clone (c) | 4.0e-15 | 1e-12 |
| T-f, `corridor_turns`, 10 steps | 6.5e-19 | 1e-12 |
| T-uniform (three mazes) | 0.0, 6.8e-16, 2.1e-14 | 1e-12 |
| T-message | 0 failures in 745 cases over 56 region maps (6 shipped, 50 seeded random) | 0 |
| Bound, `hierarchical_maze`, strength 4 and 20 | 2.017875 and 2.1700858267 | 2.1700858697 (18 regions) |

T-off: 42 digests were recorded on the base commit before any code (`evidence/l5/t_off_digests.txt` and
`t_off_recording.txt`, 18 December 2026 00:25 UTC): six specs on seven mazes. The 35 that must not change
(examples L1 to L4, and L5 without its upper block) are pinned in the test and unchanged. The other seven are
L5 as seeded, which now compiles to two levels. `git diff` under `apps/active_inference_core/lib` is empty.
The `frog_pond` T-near figure sits beside the reviewers' separate -0.0038.

### 8.2 Tests before the freeze

- **Builder, whole suite** (`mix q`: format check, compile with warnings as errors, tests; the frozen text
  also listed credo and dialyzer, which this project does not have: corrected, see 8.6),
  18 December 2026 01:27 to 01:45 UTC: exit 0; 10 + 123 + 94 + 99 + 529 + 26 + 631 passed, 1 skipped, 7
  excluded. `mix cookbook.validate`: 51 recipes, 0 errors.
- **Three test-side edits came after that run**: the full region map as a literal in `regions_test.exs`, one
  compile-only test in `harness_test.exs`, and item 13 of 7.7. A whole-suite run on the tree with the first
  two (01:46 to 02:46 UTC) had 17 timeouts and no failed assertion, on a machine at 100% CPU from other jobs;
  it was stopped and is not counted as a pass.
- **Proposer's re-run of the two-level files** (02:56 to 03:17 UTC, `--max-cases 3`, same busy machine):
  `regions_test.exs` 5 passed; `apps/agent_plane/test/two_level` 34 passed, printing the figures of 8.1 again;
  the six `workbench_web` files 36 of 38 passed, 1 skipped (the test that applies only at `:design_only`).
  The two that did not pass: T65b hit its 300 s limit (30 steps of the flat agent, no failed assertion), and
  the receipt test failed as item 13 of 7.7 describes.
- **After the fix**, `issue_65_l5_relabel_test.exs` and `harness_test.exs` again (finished 03:32 UTC): 16 passed in
  293.6 s. T65a's digest is `255317E6...2619` and T65b's `DA6B627B...4CD5`, the two recorded on master.
- A whole-suite run on the final tree is owed. It is checklist step 24 and is done after the experiment.
  (Done; see 8.6.)

### 8.3 Timing (checklist step 14), 18 December 2026 03:40 UTC

`evidence/l5/timing.exs`: one whole tick (Perceive, the planner, Act) on `hierarchical_maze` from the start
tile, repeated; one decision from a set belief, nothing about the choice printed. Elixir 1.20.4, 16
schedulers. The machine was not idle (another project's benchmark on 16 jobs and two test runs); the owner
ruled on 17 December that it never will be and that the work goes on, so these are upper estimates.

| Bundle | Alone, median of 5 | 13 at once, mean |
|---|---|---|
| Two levels (arms H, F0, R): 121 states, 1,152 outcomes, 64 plans | 2.42 s | 3.34 s |
| One level, look-ahead 30 (arms FL, FL1): 121 states, 640 outcomes, 64 plans | 3.11 s | 2.96 s |

Section 4 guessed 0.6 to 0.75 h. From these times, if every run used all 60 moves and the two small mazes
cost as much per step as the 11x11 one, the experiment would take at most 4.1 h (37,200 two-level steps and
12,000 flat ones at 13 workers, plus 20%). Runs that reach the goal stop early and the small mazes are much
smaller, so less is expected. No rule in this packet depends on the duration; nothing is changed for it.

### 8.4 Freeze

The owner was asked once, on 17 December 2026 (local time), whether the frozen state may be committed and
pushed, and answered "Commit and push". The freeze is the commit that adds this file, on branch
`freeze/l5-two-level`; `receipt_start.txt` beside the trace names it.

### 8.5 Experiment, 18 December 2026

**Run record.** One attempt at full scale. Nothing was aborted and no attempt was invalid. No run of the
agents under test was made before it.

- Command, from `active_inference/`, started detached with output to a log:
  `L5_EXPERIMENT_SCALE=full L5_EXPERIMENT_OUT=<repo>/.experiment/l5_run1 mix test --only slow_experiment apps/workbench_web/test/integration/l5/two_level_experiment_test.exs`
- Start receipt 03:50:49 UTC, end receipt 05:14:14 UTC. Base commit
  `d3e3a2382d2c9c6cb490bbd7caa2511236f1e220` (the freeze of 8.4), `git status --porcelain` clean, both times.
  The two receipts differ in the time line only: all 31 hashes are the same at the end as at the start.
- Elixir 1.20.4, OTP 29, 16 schedulers, 13 workers. Wall time 4,989 s (1 h 23 min). ExUnit: 1 passed in
  5,007.3 s, exit 0. The machine was busy with other jobs throughout, as in 8.3.
- 820 runs, 25,212 rows. Trace SHA-256
  `B097B118457490D36C145ECA4EB42764EF9289BF3EF8C4E3D14F576D7F64FA83` (20.2 MB; 2.2 MB compressed). The trace
  is not in the repository.
- Kept in `evidence/l5/`: `experiment_run1.txt` (the whole log), `experiment_report.txt`,
  `receipt_start.txt`, `receipt_end.txt`, `recompute_run1.json`. In the log and the report the local folder in
  front of the trace path is replaced by `<repo>` and carriage returns are removed; nothing else is changed.
- This file was edited after the run (the status line and this section), so its hash no longer equals the
  receipt's `DA6FA617...14FC`, which is of the file in the freeze commit. `two_level_release.ex` was edited
  after the run too, to record the figures.

**Gates.**

| Gate | Set beforehand | Measured | Result |
|---|---|---|---|
| W1 | H reaches the goal in 180 of 200 runs or more | 200 of 200 | pass |
| W2 | share(H) - share(F0) at least 0.30 | 1.000 - 0.017 = 0.983 | pass |
| W3 | share(H) - share(R) at least 0.30 | 1.000 - 0.033 = 0.967 | pass |
| T-certain, every upper step of every run | at least 0.99 | lowest 0.99915 (10,026 upper steps) | pass |
| T-sum, every upper step of every run | belief gap and F spread at most 1e-12 | largest 1.7e-15 and 2.8e-15 | pass |

No call raised. The trace also carries the belief gap on ticks where no upper step ran; there the upper belief
is the one held from the last upper step, so the gap is not zero (up to 8.5e-4). T-sum is defined on upper
steps only.

**The 11x11 maze** (`hierarchical_maze`; shortest path 16 moves; 60 moves at most).

| Arm | Reached | 95% interval | Moves when it reached (median, mean) | Mean with the 60s counted in | Blocked moves | Mean time per move |
|---|---|---|---|---|---|---|
| H, two levels | 200 of 200 (100%) | 98.1% to 100% | 21, 21.82 | 21.82 | 1,029 of 4,365 | 3.55 s |
| F0, upper level off | 1 of 60 (1.7%) | 0.3% to 8.9% | 59, 59 | 59.98 | 1,543 of 3,599 | 2.94 s |
| R, random next region | 2 of 60 (3.3%) | 0.9% to 11.4% | 45.5, 45.5 | 59.52 | 833 of 3,571 | 3.41 s |
| FL, flat, look-ahead 30, temperature 2 | 100 of 100 (100%) | 96.3% to 100% | 19, 19.30 | 19.30 | 304 of 1,930 | 4.64 s |
| FL1, the same at temperature 1 | 100 of 100 (100%) | 96.3% to 100% | 16, 16.29 | 16.29 | 29 of 1,629 | 4.51 s |

No run in any arm reached the goal on its 60th move.

**Sentence, by first match** (the second row of section 4's table), as the harness printed it:

> On the 11x11 maze, within 60 moves, 200 runs: one agent whose model has two levels. The upper level covers
> regions of the maze: it scores plans over regions and predicts which region comes next. The lower level
> covers tiles: it takes that prediction as its preference for the region it will see next, and makes the
> moves. With the upper level, plans of 3 moves reached the goal in 100% of runs; without it, 1.7%; with a
> random next region, 3.3%.

**Always with:**

> A flat agent that looks 30 moves ahead reached the goal in 100% of runs at the same temperature (today's
> example, at temperature 2: 100%). It reaches the goal too.

**Reported, deciding nothing.**

- **The flat agent does as well, in fewer moves.** With a 30-move look-ahead it reached the goal in every run,
  in a median of 16 moves at temperature 1 (the shortest path is 16) and 19 at temperature 2. The two-level
  agent took a median of 21. The two-level agent is not better at reaching the goal. What the run shows is
  that plans 3 moves deep reach a goal 16 moves away when the upper level sets the next region, and do not
  when it is off or names a random region.
- **Upper steps against the assumed 0.9.** In arm H, 1,007 of 1,618 counted upper steps (62.2%) ended in the
  region `m` named. The model's 0.9 is too high by about 28 points; it is fixed, not learned.
- **Arm R goes where it is pointed.** 1,243 of its 1,718 counted upper steps (72.4%) ended in the region its
  swapped `m` named, a random neighbour, and it reached the goal in 2 of 60 runs.
- **Arm F0's upper-step figure has no meaning.** The report prints "502 of 1,465 (34.3%)" for it. With a
  uniform `m` every region ties, and the tie rule names region 0, the start region. So that figure counts how
  often the agent was in its start region at the next upper step. The same holds for F0's figure on the two
  small mazes. It is a fault in what the report prints for that arm; no gate uses it.
- **Time per move.** 3.55 s for H against 4.51 s and 4.64 s for the flat agent, with 13 runs at once on a busy
  machine: one measurement under load, not a benchmark. The first move of each of the first 13 runs took 13.3
  to 13.5 s; no other move took over 10 s. The step budget is 28 s.

**The two small mazes** (50 seeds per arm; reported, deciding nothing). "At 60 moves a random walker reaches
the goal in about half the runs here", so these say little.

| Maze | Arm | Reached within 60 moves | Within the same multiple of the shortest path | Median moves when it reached |
|---|---|---|---|---|
| `forked_paths` | H | 50 of 50 (100%) | 50 of 50 within 26 | 8.5 |
| `forked_paths` | F0 | 20 of 50 (40%) | 9 of 50 within 26 | 27.5 |
| `forked_paths` | R | 31 of 50 (62%) | 14 of 50 within 26 | 29 |
| `deceptive_dead_end` | H | 50 of 50 (100%) | 50 of 50 within 30 | 10 |
| `deceptive_dead_end` | F0 | 7 of 50 (14%) | 7 of 50 within 30 | 25 |
| `deceptive_dead_end` | R | 36 of 50 (72%) | 19 of 50 within 30 | 26 |

Upper steps that ended in the region `m` named, for H: 101 of 134 (75.4%) on `forked_paths` and 156 of 226
(69%) on `deceptive_dead_end`.

**Independent recomputation.** `elixir apps/workbench_web/test/support/l5_recompute_trace.exs <trace>`, run
by the proposer as a separate process after the run, reads the trace alone. It gives the same counts for every
arm on every maze (runs, reached, moves of each run that reached, total moves, upper steps counted and
succeeded) and W1, W2 and W3 all true (`evidence/l5/recompute_run1.json`). The harness made the same
comparison inside the run and printed that it agrees.

**Counts made after the run, not set beforehand** (the proposer's own reading of the trace; they decide
nothing and were not reviewed):

- Of arm H's 611 counted upper steps that did not end in the named region, 604 ended with the agent still in
  the region it started the step in, and 7 in some third region. An upper step ends after 3 ticks whether or
  not the agent has left its region, so most of the shortfall against 0.9 is steps that ran out of ticks, not
  steps that went the wrong way. Of the 1,014 that left their region, 1,007 went to the one named.
- In arm R the swapped `m` named the neighbour drawn in 1,777 of 1,778 upper steps on the 11x11 maze.

**No-go conditions** (top of this document): W1, W2 and W3 pass; T-clone passes and the lower A, B and D do not
change when the upper level acts (T-e), with every tile belief within 1e-12 (T-f), as 8.1 records on the same
files the receipts hash. None is met. The example, labels, ports, catalogue and guide stay at `:two_level`, and
`WorldModels.Spec.TwoLevelRelease` now holds the measured shares, written as counts: H 200/200, F0 1/60,
R 2/60, FL 100/100, FL1 100/100. `l5_two_level_figures_test.exs` holds those numbers, and the sentence on the
example's page, to `evidence/l5/experiment_report.txt`.

**What this does not show.** Section 6's limits stand unchanged. One maze decided the result; the partition
and the region report are given, not learned; the upper level could be a fixed table and the run could not
tell; and the comparison with a flat agent is of plan depth needed, not of success.

### 8.6 After the experiment, 18 December 2026

Nothing here changes a gate, a figure or a sentence of 8.5.

**Whole suite on the two-level tree** (the freeze commit plus the edits of 8.5), 05:21 to 05:29 UTC:
`mix q` exit 0 (format check, compile with warnings as errors, tests): 10 + 123 + 94 + 99 + 529 + 26 + 636
passed, 1 skipped, 8 excluded. `mix cookbook.validate`: 51 recipes, 0 errors.

**A correction to 8.2.** As frozen, 8.2 said `mix q` runs credo and dialyzer. It does not: the project has
neither, and `mix q` is a format check, a compile with warnings as errors and the tests. The line is corrected.

**Combined with the other work of these two days.** The base of the freeze (`e382fdf`) was a snapshot of
another session's unfinished audit fixes. That session finished as commit `4778ceb`. This work and the Bird
Meadow work (`bird-meadow-complex-resonant.md`) were put on top of it together. Two files needed merging by
hand, `CHANGELOG.md` and `docs_claims_test.exs`. `4778ceb` brought a new guard (#78): a module attribute may
not hold a compiled regex, because that does not compile on Elixir 1.18 with OTP 28. It failed on three
attributes in test files of this work and the bird work (`@levels_as_agents` and `@banned` in
`docs_claims_test.exs`, `@forbidden` in `meadow_song_claims_test.exs`). Each is now a function; what they
check is unchanged.

**Looked at in a browser** (the combined tree, served locally; item 12 of 7.7):

- Builder, the L5 example. The titles read "upper level (meta_agent)" and "lower level (sub_agent)", and the
  three port labels are section 6's. But the labels made the two blocks so wide that the lower block covered
  the upper block's output port and the wire between the levels. Fixed in three places: a block that has port
  labels is sized to the measured width of its labels (LiteGraph's own estimate was about twice the text); a
  block that would cover an earlier one is moved down when a spec is opened, so saved copies with the old
  positions open without overlap; and the seeded example has a stacked layout, the upper level across the top.
  Positions are not part of the spec's hash or of what it compiles to. Seen after the fix: both blocks, all
  four port labels and the wire between the levels are in view at the default size. The wire passes behind
  the lower block on its way to the `preference` port on that block's left side.
- Labs, L5 on the 11x11 maze: "Planner: hierarchical", 121 states, 1,152 outcomes. Create, then Run: the page
  showed "Goal reached after 18 steps." One run, seen once; 8.5 has the measured rates.
- The example's page shows the pass sentence, the flat-agent sentence and "The region map is given, not
  learned." It offered a "Run this agent" button for every maze, the cue maze included, where the two-level
  model is refused ("Compile failed", with the reason). The page now offers only the mazes the spec compiles
  for and says which it leaves out and why, in the compiler's words (`l5_example_page_mazes_test.exs`).
- Guide screenshots: the in-app guide has none of L5. The pictures under `blog-assets/` are a dated blog
  series and were left as they are.

**`ReadmeAI.MD`.** The two files that said L5 is multi-agent or runs on the composition runtime are corrected
(`apps/composition_runtime/ReadmeAI.MD`, `apps/world_models/lib/world_models/seeds/ReadmeAI.MD`).

**One evidence file edited.** In `evidence/l5/t_off_recording.txt` the local folder in eight build-tool
warnings is replaced by `<repo>`. The copy in the freeze commit has the full path; nothing else differs.

**Whole suite on the combined tree**, after all of the above (commit `4778ceb` plus this work and the bird
work, uncommitted), 05:46 to 05:53 UTC: `mix q` exit 0: 10 + 123 + 94 + 99 + 558 + 26 + 653 passed (1,563),
1 skipped (the test that applies only at `:design_only`), 9 excluded (tests tagged
`:slow_experiment`, `:flaky` or `:qwen_live`). `mix cookbook.validate`: 51 recipes, 0 errors. Two files were edited while that run
was under way (this section and `t_off_recording.txt`); the six test files that read them were run again
afterwards: 49 passed. `mix format --check-formatted` exit 0. An earlier run on the same tree, before the
browser fixes, gave 1,560 passed.

### 8.7 After the first run of GitHub's checks, 18 December 2026

The work was pushed as commit `dfd5024` and opened as pull request 376. GitHub ran its eight checks on
Elixir 1.18.4 and OTP 27.3, on Linux. Six passed. "Compile + fast suite" and "Each app on its own" failed,
both on one test: T65b of `issue_65_l5_relabel_test.exs`. Every other test passed (1,573 tests, 1 failure).

**What differed.** T65b ran the flat L5 agent for 30 steps and compared a SHA-256 digest of the run (each
step's action, state belief and policy posterior) with the digest measured on master. On GitHub the run had
the same 20 actions as on this Windows machine, in the same order, and reached the goal at the same step. Its
digest was `4EAA46C6...CBA3` where the recorded one is `DA6B627B...4CD5`. So the beliefs differ between the
two kinds of machine in their last binary digits. The cause was not traced further than that; the two
machines differ in operating system, in Erlang/OTP version and in the mathematics library the runtime uses.
T65a, the digest of the compiled model, matched on GitHub, and so did all 35 digests of
`l5_t_off_digests_test.exs`: the compiled models are the same bit for bit, and only the numbers a run
computes from them differ.

**What this says about the test, and about the claims.** T65b had only ever run on Windows: it arrived with
commit `4778ceb`, which was never pushed on its own. A digest of floating-point results is reproducible on one
kind of machine, not across them. No result in section 8.5 depends on T65b. It is an identity gate for the
flat agent, and the experiment's counts come from the trace, recounted by a separate script.

**The change.** T65b now compares a run with the recorded run number by number:

- The run the digest was measured on is kept as text in `evidence/l5/t65b_flat_run.term`. The test requires
  that file's digest to be `DA6B627B...4CD5`, the digest measured on master, so the file cannot be replaced by
  a different run.
- The actions must be the same, in the same order.
- Every state belief and every policy probability must be within 1e-9 of the recorded one. The test prints
  the largest difference.

On this Windows machine the largest difference is 0 and the run's own digest is still `DA6B627B...4CD5`
(`mix test` on that file and on `l5_t_off_digests_test.exs`, 12:24 UTC: 9 passed). On GitHub's next run
(commit `e33427c`, run 50314992134, Linux, Elixir 1.18.4 on OTP 27.3) the run took the same 20 actions, its
digest was again `4EAA46C6...CBA3`, and the largest difference from the recorded run was
1.3877787807814457e-17. T65b passed, and all eight checks passed: `mix q` there ran 1,600 tests with
0 failures.

**What is weaker than before.** Gate T-off, as frozen, asked for the flat agent's run to be the recorded one
"belief for belief". On the machine the recording was made on that still holds exactly. On another kind of
machine the test now accepts beliefs that agree to nine decimal places, with identical actions. The test
file's own notes say this.

**A limit this exposes.** A seeded run replays bit for bit on one machine. Across operating systems the last
digits of its numbers can differ. In the one run compared here the actions were identical; where two plans
score almost the same, a difference in the last digits could in principle change which is chosen. The traces
of both experiments were produced, and recounted, on this one machine.
