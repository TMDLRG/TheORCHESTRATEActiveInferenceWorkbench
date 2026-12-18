# Audit leftover #65: the L5 hierarchical example — registered gates (written before any after-run)

Registered 2026-12-17T18:29Z, before the change was implemented and before any after-run. Review record:
lab-team review of 17 December 2026, merged verdicts: **Option A** (run L5 as two levels in Labs, coupling
through `select_sector/2`) **REJECTED**; **Option B** (honest relabel, remove the knobs that do nothing)
**SIGN-WITH-CHANGES**. Option A is not implemented. Results are recorded at the end of this file with the
logs. Reviewers are AI agents; no person has reviewed this. Base: `origin/master` f66d07e. Evidence folder:
`audit-rest-evidence/65/` (session notes).

## 1. Faults (measured on master)

- Labs and Studio compile the L5 example to **one flat agent** (121 states, 64 policies, horizon 3) on the
  hierarchical maze; no page runs a second level.
- The canvas knobs `sector_count` (meta_agent), `macro_horizon` (meta_agent) and `micro_horizon` (sub_agent)
  change nothing: compiling the example with 2 or 64 sectors, macro horizon 1 or 10, micro horizon 1 or 10
  gives the same bundle (RED Experimentalist re-check; regenerated in `65/before_knobs_inert.log`). The base
  horizon is 3, not `micro_horizon` 2.
- Text claims a coupling that does not run: the meta_agent block "whose policy posterior sets the
  sub-agent's preference vector" (block schema), "whose policy becomes the sub-agent's preference"
  (topology); the context-switch recipe says there is "no sector-level generative model" (there is one, as a
  library: `AgentPlane.SectorModel`); a recipe names a "prediction error exceeds a threshold" trigger that is
  not implemented; `AgentPlane.Hierarchical` says "the meta-agent selects a context" (the caller's code does).
- In the library, `select_sector/2` rebuilds the base model with a new goal tile, i.e. it rewrites the base
  likelihood A (a belief), not the preference C; `switch_context/2` swaps C. Option A's review found this
  coupling unsound (2.94 nats per tick of evidence against standing on the real goal).

## 2. The change (model unchanged)

- Remove `sector_count`, `macro_horizon` and `micro_horizon` from `WorldModels.Spec.BlockSchema` and from the
  L5 seed's params. `BlockSchema.validate/2` drops unknown keys, so an old spec that still carries them stays
  valid.
- Keep the meta -> sub `preference` port and the seeded wire; label it design-only, "preference (drawn, not
  executed)".
- Text: meta_agent and sub_agent block descriptions ("Design-only: ..."), the example catalogue's tagline and
  world note, the Labs and Studio label "Example — L5 Hierarchical (design; runs one level)", both hierarchical
  recipes, the `AgentPlane.Hierarchical` moduledoc ("The caller selects a context"), and an "L5 hierarchical
  example" note in `OPS.md`.
- Also in the block schema (from the #146 review): the perceive block's `n_iters` description becomes "Upper
  limit on eq-4.13 passes per perception step. The sweep stops once beliefs change by less than 1e-6. The
  default exact path stops after 1–2 passes." Its default (8) is unchanged.

## 3. Gates (paired: HEAD is the control; the only variable is the three fields plus the relabel)

- **T65a (compiled identity).** `SpecCompiler.compile/3` of `example-l5-hierarchical-composition` on
  `hierarchical_maze`: the bundle (ignoring `bundle_id`, `spec_id` and any provenance key) and `agent_opts`
  equal HEAD's. Measured as a digest on master (`on_master.sh`) and after the change; the test pins HEAD's
  digest.
- **T65b (trajectory identity).** A 30-step L5 run as Labs starts it (`WorkbenchWeb.Episode`, the compiled
  bundle and `SpecCompiler.episode_opts/1`, a fixed session id, the compiled `rng_seed`): the action series and
  the per-step marginal state-belief series are bit-identical to HEAD's (digest pinned from HEAD).
- **T65c (back-compat).** An old spec carrying the knobs (HEAD's seed values 4 / 3 / 2, and the extremes 2 and
  64, 1 and 10, 1 and 10) validates with `errors == %{}` for every block, passes `SpecCompiler.validate/1`, and
  compiles to the same bundle as the new seed (ignoring ids).
- **T65d (claims, in `docs_claims_test.exs`).** No "policy (posterior) sets/becomes ... preference" and no "no
  sector-level generative model" anywhere in the block schema, the topology, the example catalogue, the
  recipes or the port labels.
- **Schema/seed.** meta_agent and sub_agent have no fields; the seed's meta and sub params are empty; the
  meta -> sub wire is still seeded and its port label says "drawn, not executed".

**FALSIFIES:** any compiled or trajectory difference from HEAD; any surviving coupling claim; an old spec
rejected.

## 4. Claim fence

Labs and Studio run one flat agent for L5 (its lower level: 121 states on the 11x11 maze, 64 policies,
horizon 3). The meta block is design-only. `AgentPlane.SectorModel` and `AgentPlane.Hierarchical` exist as a
library driven by the caller's own loop. A two-level runner (Option A) was reviewed and rejected because its
coupling rewrote the base A; a new design must couple the levels through C or D and pass its own review (owner
decision).

## 5. Results (recorded 2026-12-17, after the gates above)

Base f66d07e with the change uncommitted in the worktree; master-side runs put the files listed in
`65/files_swapped.txt` back to HEAD with `on_master.sh`. Logs in `audit-rest-evidence/65/` (session notes).

| Gate | Master (before) | Change (after) | Verdict |
|---|---|---|---|
| Knobs inert | sector_count 2/64, macro_horizon 1/10, micro_horizon 1/10 each compile equal to the seed: true (`before_knobs_inert.log`) | the same, and the schema has no such fields (`after_knobs_inert.log`) | the knobs did nothing; removed |
| T65a compiled identity | 121 states, 64 policies, horizon 3, `planner: :naive`; digest 255317E6...2619 | the same digest (`after_tests.log`, `after_knobs_inert.log`) | PASS |
| T65b trajectory identity | the agent reaches the goal at step 20 of the 30-step budget; actions and per-step beliefs and policy posteriors digest DA6B627B...4CD5; a second run is identical | the same digest and action list (`after_tests.log`) | PASS (20 steps compared: the run ends at the goal) |
| T65c back-compat | old knob values validate, compile identically | old specs (4/3/2, 2/1/1, 64/10/10) validate with no errors and compile to the new seed's model | PASS |
| Schema/seed, labels | knobs present; descriptions claim the coupling; port has no label; Labs/Studio say "Example — L5 Hierarchical" (`before_tests.log`, 3 failures) | knobs gone, "Design-only", port label "preference (drawn, not executed)", "Example — L5 Hierarchical (design; runs one level)" in Labs and Studio | PASS |
| T65d claims | block schema meta_agent matches the coupling pattern; OPS has no L5 note (`before_tests.log`, 2 failures) | no match in block schema, topology, catalogue, any recipe or any port label; OPS L5 note present | PASS |
| `mix cookbook.validate` | | 51 recipes, 0 errors (`after_cookbook_validate.log`) | PASS |

Identity gates (T65a-c) pass on master by design; the five other new tests fail on master and pass after.

## 6. After this note: the two-level example was built

Decided 17 December 2026 (owner): build a working two-level example instead of leaving L5 as a relabel. The
new design couples the levels through C, as section 4 required, and went through its own review:
`l5-two-level-model.md`. Its experiment ran on 18 December 2026 and passed the three gates set beforehand
(section 8.5 of that document), so the L5 example now compiles to one agent with a two-level model and its
labels say so. `WorldModels.Spec.TwoLevelRelease` switches between that and the design-only labels of this
note. Two things in section 4 are no longer true: `AgentPlane.SectorModel` has been removed, and Labs and
Studio no longer run L5 as one flat agent unless that switch is set to `:design_only`. T65a and T65b still pin
the flat model, compiled from the example without its upper block; their digests are unchanged.

## 7. T65b on another kind of machine (18 December 2026)

T65b compared a digest of the 30-step run. It passed on Windows and failed on GitHub's Linux machines, where
the run has the same 20 actions but its beliefs differ in their last binary digits. Since 18 December it
compares the run with the recorded one number by number: the same actions, and every belief and policy
probability within 1e-9. The recorded run is in `evidence/l5/t65b_flat_run.term`, and the test requires that
file's digest to be the one in section 5. Section 8.7 of `l5-two-level-model.md` has the details.
