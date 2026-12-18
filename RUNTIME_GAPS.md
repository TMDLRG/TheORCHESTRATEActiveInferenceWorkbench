# Runtime Gaps — Cookbook Coverage Map

**Ticket G1.** An inventory of the Active Inference runtime, and the plan that set it against the 50-recipe cookbook planned in D7/D8/D9. The plan required every recipe to be **runnable end-to-end on real native Jido** (no scaffold banners, no disabled buttons). 51 recipes shipped, and not all of them are runnable: the root `README.md` gives the number of runnable recipes and of worked examples. The first part of this document lists what exists; the rest is the plan as it was written.

> **Status, 18 December 2026.** The plan (from "Wave → runtime coverage map" to the end) is kept as written and does not describe the code today. Of the tickets it schedules, these shipped: G2 (`:frog_pond`, `:sinusoid_tracker`), G3 (`PredictiveCodingPass`), G4 (`GeneralizedFilter` + `ContinuousStep`), G6 (the `BundleBuilder` options, as plain keyword options, not Zoi schemas) and G8 (`/labs?recipe=`). G7 shipped in part: the Builder has blocks for the planners, the two Dirichlet learners, skills and the two-level example, but none for predictive coding or the continuous filter (`WorldModels.Spec.Topology`). G5 shipped as a library, `AgentPlane.Hierarchical`: one agent's preferences switched between named contexts, not the stacked pair the plan below describes. The L5 example is one agent as well; whether it runs one level of its model or two is in the L5 note in `OPS.md`. The inventory below was checked against the code on 18 December 2026.

---

## Current runtime inventory (checked against the code, 18 December 2026)

### Agent actions — [agent_plane/lib/agent_plane/actions/](active_inference/apps/agent_plane/lib/agent_plane/actions/)

13 action modules.

| Action module | Purpose | Book ref |
|---|---|---|
| `AgentPlane.Actions.Perceive` | Update the state beliefs q(s) from an observation | Eq 4.13 / B.5 |
| `AgentPlane.Actions.Plan` | Compute F and G per policy and the policy posterior q(π); choose the action | Eq 4.14 / B.9 |
| `AgentPlane.Actions.Act` | Emit the chosen action as an ActionPacket | — |
| `AgentPlane.Actions.Step` | One full perceive → plan → act tick | — |
| `AgentPlane.Actions.BeginEpisode` | Return the state belief to D for a new episode; keep the learned model | — |
| `AgentPlane.Actions.SophisticatedPlan` | Policy enumeration at a deeper horizon, with an optional beam. The recursive form of sophisticated inference (a search over imagined observations) is not implemented | Eq 4.14 / Ch 7 |
| `AgentPlane.Actions.HierarchicalPlan` | Two-level planning inside one agent: the region level's prediction of the next region becomes the tile level's preference (C), then `Plan` runs | Eq 4.14 / B.9 |
| `AgentPlane.Actions.DirichletUpdateA` | Count-based update of observation model A | 7.10 |
| `AgentPlane.Actions.DirichletUpdateB` | Count-based update of transition model B, per action | 7.10 |
| `AgentPlane.Actions.PredictiveCodingPass` | One 2-level predictive-coding pass over a scalar observation | Ch 5 / Fig 5.5 |
| `AgentPlane.Actions.ContinuousStep` | One continuous-time inference step (1 state, 1 sensor, 2 orders of motion) | — |
| `AgentPlane.Actions.SwapContext` | Swap the agent's preference vector C | — |
| `AgentPlane.Actions.GreedyLoudest` | One-step greedy choice by predicted pragmatic value. A comparison baseline: it does not use expected free energy | — |

### Agent skills — [agent_plane/lib/agent_plane/skills/](active_inference/apps/agent_plane/lib/agent_plane/skills/)

6 skill modules. `AgentPlane.Skills.Registry` lists the first five for the Builder's `skill` block; `GeneralizedFilter` is not in it.

| Skill module | Returns | Book ref |
|---|---|---|
| `AgentPlane.Skills.ShannonEntropy` | H[p] | — |
| `AgentPlane.Skills.KLDivergence` | KL[q‖p]; `:infinity` for disjoint support | behind 2.5 and 2.6 |
| `AgentPlane.Skills.Softmax` | σ(v) over log-potentials | 4.14 / B.9 |
| `AgentPlane.Skills.ExpectedFreeEnergy` | G(π) = ambiguity + risk (reported as epistemic and pragmatic) | 2.6 / 4.10 |
| `AgentPlane.Skills.VariationalFreeEnergy` | `f`, `accuracy` and `entropy` for a given q | 2.5 / 4.11 |
| `AgentPlane.Skills.GeneralizedFilter` | One filter step in generalised coordinates: position and velocity of 1 hidden state from 1 sensor | — |

### Agent entry points

- `AgentPlane.ActiveInferenceAgent` — the `Jido.Agent` itself.
- `AgentPlane.BundleBuilder.for_maze/1` — builds a generative model (A, B, C, D and the policies) from maze options such as `horizon`, `policy_depth` and `preference_strength`. Other builders are in `agent_plane/lib/agent_plane/bundle_builder/`: `Birdsong`, `CueTask`, `Meadow`, `MeadowOffset`, `MeadowSong` and `TwoLevel`.
- `AgentPlane.Runtime` — starts agents as supervised `Jido.AgentServer` processes.
- `AgentPlane.Hierarchical` — a library that switches one agent's preferences (C) between named contexts. No page runs it.
- `AgentPlane.EquationMap` — maps functions of the math core to equation ids, for the Glass Engine.

### Worlds — [world_plane/lib/world_plane/worlds.ex](active_inference/apps/world_plane/lib/world_plane/worlds.ex)

Seven mazes registered via `WorldPlane.Worlds.all/0`:

1. `:tiny_open_goal` — 3×3; a two-step corridor, to check the plumbing end to end.
2. `:corridor_turns` — 5×5; a corridor with one turn.
3. `:forked_paths` — 7×6; a fork whose left branch is a dead end.
4. `:deceptive_dead_end` — 7×6; the straight line toward the goal ends in a pocket, and the route first moves away from the goal.
5. `:hierarchical_maze` — 11×11; the goal is 16 moves from the start.
6. `:frog_pond` — 5×3; an open pond with the goal in the middle and a noisy goal cue (`cue_noise` 0.25).
7. `:cue_t_maze` — 5×5; a T-maze with a cue alcove next to the start and a decoy arm.

Not mazes: `WorldPlane.ContinuousWorlds.all/0` holds one continuous-time world, `:sinusoid_tracker`. The Bird Meadow and Birdsong worlds are `WorldPlane.Worlds.BirdMeadow` and `WorldPlane.Worlds.BirdsongCallResponse`.

Engine: `WorldPlane.Engine` (generative process, collisions, terminal). Encoder: `WorldPlane.ObservationEncoder`.

---

> **Plan, kept as written.** Everything from here to the end of this file is the plan as it was written before the recipes shipped. It does not describe the code today. The status note at the top says what shipped and what differs; notes in italics mark three rows that turned out differently.

## Wave → runtime coverage map

### Wave 1 — 10 MVP recipes (D7)

All runnable on the current runtime. No G dependencies.

| Theme | Count | Actions/Skills/World |
|---|---|---|
| Bayes — single-step, sequential, odds-form | 3 | Perceive + Softmax skill; `tiny_open_goal` as a stub world or no-world (pure belief updates) |
| POMDP — full-trajectory, epistemic win, plan-depth | 3 | Perceive/Plan/Act; mazes `tiny_open_goal`, `forked_paths`, `deceptive_dead_end` |
| Free Energy — VFE decomposition, EFE decomposition | 2 | VariationalFreeEnergy + ExpectedFreeEnergy skills; no world (compute on fixed q, p) |
| Planning-as-Inference — softmax temperature, horizon depth | 2 | Plan + Softmax + BundleBuilder; `forked_paths` |

**Gaps for Wave 1:** none.

### Wave 2 — 20 recipes (D8)

| Theme | Count | Actions/Skills/World | Gap |
|---|---|---|---|
| Perception | 5 | Perceive + ShannonEntropy + KlDivergence | none |
| Epistemic (info-gain) | 5 | Plan with EFE dominance on epistemic term; `forked_paths`, `corridor_turns` | none |
| Preference/Pragmatic (C-vector engineering) | 5 | Plan with EFE dominance on pragmatic term; `BundleBuilder` with `C_preference_override` | **G6** (`C_preference_override` option on BundleBuilder) |
| Multi-modal (Jumping Frog patterns) | 5 | Perceive with two channels; new world fixture | **G2** (2-channel non-maze world: `:frog_pond`) |

**Gaps for Wave 2:** G2 (+1 world), G6 (BundleBuilder option). Small.

### Wave 3 — 20 recipes (D9)

| Theme | Count | Actions/Skills/World | Gap |
|---|---|---|---|
| Dirichlet Learning | 5 | DirichletUpdateA/B; BundleBuilder `learning_enabled: true` | **G6** (learning flag) |
| Sophisticated Planning | 5 | SophisticatedPlan; `deceptive_dead_end`, `hierarchical_maze` | none |
| Predictive Coding (Laplace Tower recipes) | 5 | New action `PredictiveCodingPass` over a 2-level hierarchy | **G3** |
| Continuous-Time (generalized coords) | 3 | New skill `GeneralizedFilter` + action `ContinuousStep`; new world `:sinusoid_tracker` | **G4** (+ G2 for the world) |
| Hierarchical composition | 2 | New agent variant `AIA.Hierarchical` (2 stacked `ActiveInferenceAgent`s via `Jido.Signal`) | **G5** (+ uses existing `:hierarchical_maze`) |

---

## G-ticket ownership

| Ticket | Closes |
|---|---|
| **G1** *(this doc)* | — |
| **G2** | 2 new worlds: `:frog_pond` (2-channel non-maze), `:sinusoid_tracker` (continuous-time fixture). |
| **G3** | `AgentPlane.Actions.PredictiveCodingPass` — pure action that runs 2-level top-down prediction + bottom-up error over the existing VFE skill. Unit test on a 2-level fixture. |
| **G4** | `AgentPlane.Skills.GeneralizedFilter` + `AgentPlane.Actions.ContinuousStep`. Narrow scope: 1 hidden state, 1 sensor, 2 orders of motion. Unit test reproduces eq 8.1 dynamics on `:sinusoid_tracker`. |
| **G5** | `AgentPlane.ActiveInferenceAgent.Hierarchical` supervised pod (see `knowledgebase/jido/11-pods.md`). 2-level test shows upper-level context changing lower-level A matrix. *Not built this way. What shipped, `AgentPlane.Hierarchical`, switches the preferences (C). The two-level example also passes down a preference (C), not a likelihood (A).* |
| **G6** | `BundleBuilder` options: `precision_vector`, `C_preference_override`, `learning_enabled`. Each Zoi-schema'd and consumed by existing actions. *Shipped as plain keyword options of `BundleBuilder.for_maze/1`; the preference option is spelled `c_preference_override`.* |
| **G7** | Topology-registry entries for every new block so `/builder` palette surfaces them. *Shipped in part: there is no block for predictive coding or for the continuous filter.* |
| **G8** | `/labs` accepts `?recipe=<slug>` — hydrates spec + world from `Cookbook.Loader` and boots an episode without the builder detour. |

Every recipe in `priv/cookbook/*.json` (schema: `priv/cookbook/_schema.yaml`) must declare `runtime.actions_used` and `runtime.skills_used` that resolve against the live modules. `mix cookbook.validate` (ticket D1) exits non-zero if any referenced module does not exist, and CI runs it (job "Compile + fast suite"). This is the tripwire that guarantees "everything runs on real native Jido."

---

## Execution order

1. **G2** ships early (two world fixtures; unblocks Wave-2 and Wave-3 continuous recipes).
2. **G6** ships alongside G2 (needed by Wave-2 preference recipes).
3. **D1 / D2 / D3 / D4 / D5 / D6 / D7** ship once G2 + G6 land — Wave 1 needs nothing extra.
4. **D8** ships after G2 + G6.
5. **G3** ships before D9 predictive-coding recipes.
6. **G4** ships before D9 continuous-time recipes.
7. **G5** ships before D9 hierarchical recipes.
8. **G7 / G8** ship any time after G2–G6 are in.

The validator in D1 is the gate — no recipe ships with unresolved runtime references.
