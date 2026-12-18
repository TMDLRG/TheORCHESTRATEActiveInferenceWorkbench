# Audit leftover #14: Bird Meadow tiers — registered gates (written before any after-run)

Registered 2026-12-17T18:26Z, before the change was implemented and before any after-run. Review record:
lab-team review of 17 December 2026 (Math-Breaker, Systems Architect, RED Experimentalist, Embodiment
Designer, AIF Core Theorist merge), merged verdict **SIGN-WITH-CHANGES**. Results are recorded at the end of
this file, next to their gates, with the logs. Reviewers are AI agents; no person has reviewed this.
Base: `origin/master` f66d07e. Evidence folder: `audit-rest-evidence/14/` (session notes).

## 1. Faults (measured on master, `14/before_p14.log`, `14/before_p14b.log`)

1. **Complex and Resonant ignore the preferred song.** Their policy posterior is the same whatever the
   preferred token: total variation (TV) between a t1 and a t4 bird 2.6e-15 to 9.0e-15 after silence, a
   medium t1 song from the south and a loud t4 song from the east, depth 1; 7.2e-16 at uniform D.
2. **Every bird sings all four songs alike.** Simple, Complex and Resonant plan over the world's nine actions
   (`:stay`, four moves, `:sing_t1..t4`). The four `sing_*` actions have the same B and the same predicted
   outcomes (`self_sang` is not modelled as a consequence of acting), so each is as likely as the others: a
   bird that prefers t3 sings t1, t2 and t4 as often as t3.

## 2. Inertness proof (why Complex and Resonant cannot respond to C)

Complex/Resonant state s = (pos, pt, pp) (position x partner_token x partner_present).

- A(o | s) = f(wall_sig | pos) * g(amp, token, bearing, self_sang | pt, pp), column-normalised; the column sum
  is (sum f)(sum g), so normalising keeps the product form.
- B_a = B_pos[a] (x) B_pt (x) B_pp; only B_pos depends on the action. D = uniform(pos) x p(pt) x p(pp).
- A product likelihood and a product B keep every belief a product q(pos) q(pt, pp), so the predicted
  outcome under any policy is q(wall_sig | pi) q(h) with q(h) **the same for every policy** (h = the hearing
  and self_sang factors).
- C depends on h only (explore: amplitude and token; duet: self_sang and amplitude):
  ln C(ws, h) = l(h) - ln Z.
- Risk KL[q(o|pi) || C] = -H[q(ws|pi)] - H[q(h)] - E_q(h)[l(h)] + ln Z. Every term that involves C is the
  same for every policy; ambiguity does not involve C.

So C adds the same constant to every policy's expected free energy: the preferred token (and Resonant's
context, explore or duet) cannot change q(pi). Making these tiers respond to the song needs a new model
(section 6).

## 3. The change

- `Meadow.bird_actions/1` delegates to `MeadowOffset.actions/1`: `[:stay, :move_north, :move_south,
  :move_east, :move_west, :"sing_<preferred>"]`. `simple/1`, `complex/1` and `resonant/1` use it.
  `meadow_actions/0` (the world's nine-action vocabulary) is unchanged, and so is `convergent_bearing/1`,
  which still uses it (its pin `@bearing` stays). ConvergentBird (`MeadowOffset`) is untouched.
- No F or G term changes. Policies at depth 2: 81 -> 36.
- The Meadow page offers Convergent and Simple only; Complex and Resonant stay in the code for experiments.

**Clone effect (a behaviour change, disclosed).** Actions with identical B and identical predicted outcomes
split probability under a flat E. `:stay` and `:sing_<preferred>` remain such a pair ("singing is a tie with
staying"). Cutting five ways to hold still to two moves probability from holding still to moving: at depth 1,
with P9 the probability of holding still among nine actions,

    P6 = 2 P9 / (5 - 3 P9)      (w/M = P9 / (5 (1 - P9)), P6 = 2w / (2w + M))

With a sampled action (`:sample`, the default) and a fixed `rng_seed`, every multi-tick trajectory of Simple,
Complex and Resonant changes.

## 4. Gates (paired: HEAD is the control; the only variable is the bird's action set, and separately the page)

Reference observations (4x4 meadow): **silence** (near_wall, silence, none, none); **medium t1 south**
(near_wall, medium, t1, south); **loud t4 east** (open, loud, t4, east); `self_sang_token: :none`.
5-class projection of a policy posterior: {stationary = `:stay` + every `:sing_*`, N, E, S, W} by the first
action of each policy. **No gate is computed on action labels** (a t1 bird's `sing_t1` and a t4 bird's
`sing_t4` never match, so label-TV would add P(sing)).

- **T14-pin (tick-0 identity).** After one observation (open, medium, t1, east), preferred t1, depth 1: the
  Simple, Complex and Resonant posteriors equal HEAD's 9-action vectors (the `@simple` and `@complex` pins of
  `meadow_other_tiers_unchanged_test.exs`, commit 3421b4e) restricted to the six actions and renormalised,
  within 1e-12. The test derives the 6-vectors from the 9-vector pins at run time; they are never re-pinned
  from new output. Derived values (restricted + renormalised, order stay, N, S, E, W, sing_t1):
  - Simple: 0.18535655247660457, 0.18521916128249033, 0.12310524350485975, 0.13818384953544824,
    0.18277864072399239, 0.18535655247660457
  - Complex = Resonant: 0.1583985240166596, 0.1708007379916703, 0.1708007379916697, 0.17080073799167,
    0.17080073799167061, 0.1583985240166596
  - `@bearing` (direction-only ConvergentBird, nine actions) unchanged.
- **T14a (construction check).** For every tier in {simple, complex, resonant} and every preferred token, the
  bundle's actions are `[:stay, 4 moves, :sing_<preferred>]`; `meadow_actions/0` still has nine. In a 50-tick
  two-bird Simple run every song a bird emits is its own (true by construction; it is labelled so).
- **T14-tie.** logit(stay) == logit(sing_<preferred>) exactly (equal G and equal posterior, bit for bit), for
  Simple, Complex and Resonant, after each reference observation.
- **T14b.** Simple (depth 1): projected TV(t1, t4) > 0.01 after each reference observation.
- **T14d.** Complex and Resonant (depth 1): projected TV(t1, t4) < 1e-12 after each reference observation,
  citing the proof in section 2. Resonant: the duet C against the explore C, projected TV < 1e-12 (the claim
  "neither context changes the policy posterior").
- **T14e (disclosed, not gated except at tick 0).** Two birds on the 4x4 meadow (t1 at {0,0}, rng_seed s; t4
  at {3,3}, rng_seed s + 10000), depth 1, sampled, 50 ticks, s = 1..20, Simple and Complex: P(stationary) per
  tick (posterior mass and the share of birds that held still), master against the change. Gate at tick 0
  only (the same observation on both arms): P6 = 2 P9 / (5 - 3 P9) within 1e-12 for every seed and bird.
- **T14c (page).** `/labs/meadow` renders tier choices Convergent and Simple only; a crafted
  `select_tier` event with "complex" or "resonant" leaves the assigns unchanged.
- **Convergent identity.** `Meadow.convergent/1` on 4x4 and 8x8 (t1..t4) equals HEAD's bundle ignoring
  `bundle_id` (digest of everything else, master against the change).
- **Budget test (#91).** Complex 4x4 at depth 4 now fits: 6^4 x (4+1) x 160 = 1,036,800 <= 2,000,000. The
  refusal case moves to depth 5: 7,776 x 6 x 160 = 7,464,960. Simple 4x4 with horizon 100,000:
  6 x 100,001 x 16 = 9,600,096, still refused.

**FALSIFIES:** a tick-0 mismatch > 1e-12; Simple projected TV <= 0.01 in any reference observation; Complex or
Resonant projected TV >= 1e-12 with no model change; logit(stay) != logit(sing_<preferred>); a foreign song
emitted; a removed tier reachable from the page; any Convergent difference; any gate computed on labels.

## 5. Claim fence (what the page and docs may say)

- Simple, Complex and Resonant birds have six actions; each has one song, its own.
- Singing changes nothing a bird's model predicts, so it is chosen exactly as often as staying put. A bird does
  not sing in order to hear its song.
- Simple birds move toward the spot their model places their own song at (four fixed song posts, one per
  quadrant); the real meadow has no such spots.
- Complex and Resonant ignore the preferred song (section 2); Resonant's context swap changes C but not the
  policy posterior, so the call-response hypothesis cannot be tested with this model.

## 6. Open owner decision

**Complex and Resonant redesign.** To make these tiers respond to the song, hearing must depend on something
the bird's actions change, e.g. the partner's offset as in ConvergentBird plus the partner's song, and
`self_sang` would have to be modelled as a consequence of singing (the real fix for the stay/sing tie). That is
a new model and needs its own pre-registered experiment (`bird-meadow-approach.md` shows the standard). Until
the owner decides, the tiers stay in the code, off the page, documented as preference-inert.

**Decided 17 December 2026: build the real model.** Design, review, gates and results are in
`bird-meadow-complex-resonant.md`. The page offers the rebuilt Complex (8x8) and Resonant (4x4) birds; the
models described above stay in the code as `Meadow.complex_position/1` and `Meadow.resonant_swap/1`, off the
page. Sections 1 to 5 and 7 of this file describe those old models and are left as written.

## 7. Results (recorded 2026-12-17, after the gates above)

Base f66d07e with the change uncommitted in the worktree (other audit items were in progress in the same
worktree; master-side runs put only the files named in each log header back to HEAD with `on_master.sh`).
Logs are in `audit-rest-evidence/14/` (session notes).

| Gate | Master (before) | Change (after) | Verdict |
|---|---|---|---|
| T14-pin tick-0 identity | 9-action posteriors (`before_tests.log`: the three tier tests fail on length 9 vs 6) | Simple, Complex, Resonant equal the restricted + renormalised pins within 1e-12 (`after_tests.log`, `meadow_other_tiers_unchanged_test.exs` 4/4) | PASS |
| T14a actions (construction) | `Meadow.bird_actions/1` undefined; in the 50-tick run a t3 and a t2 bird sang 40 songs not their own (`before_tests.log`) | six actions for every tier and token; 0 foreign songs (`after_tests.log`) | PASS (by construction) |
| T14-tie | stay and sing_t1 already equal on master | equal G and equal probability, bit for bit, 3 tiers x 2 tokens x 3 observations | PASS |
| T14b Simple projected TV(t1,t4) | silence near_wall 0.0968, silence open 0.0415, medium t1 south 0.1712, loud t4 east 0.0415 (`before_p14_projected.log`) | 0.1398, 0.0609, 0.1991, 0.0609 (`after_p14_projected.log`) | PASS (> 0.01 in every observation) |
| T14d Complex/Resonant projected TV(t1,t4) | 1.1e-15 to 9.0e-15 | 1.7e-15 to 7.9e-15; Resonant explore vs duet < 1e-12 (`after_tests.log`) | PASS (< 1e-12, as the proof says) |
| T14e tick 0 | P9 (silence, near a wall): Simple t1 0.5560, t4 0.5759; Complex 0.5141 | P6: 0.3337, 0.3520; 0.2974. Max abs(P6 - 2P9/(5-3P9)) = 1.1e-16 over 40 bird-runs, both tiers (`t14e_compare_simple.log`, `t14e_compare_complex.log`) | PASS |
| T14c page | crafted "complex" event changes the tier; Complex and Resonant radios rendered (`before_tests.log`) | radios Convergent and Simple only; the event leaves the assigns unchanged (`after_tests.log`) | PASS |
| Convergent identity | digest 0A681083...E6CF | same digest (4x4 and 8x8, t1..t4, without bundle_id) | PASS |
| Budget (#91 test) | (master has no model budget) | Complex 4x4 depth 4 fits; depth 5 (7,464,960 entries) refused; Simple horizon 100,000 (9,600,096) refused | PASS |

**T14e (disclosed).** Two birds, 4x4, 50 ticks, rng_seed 1..20 (`t14e_compare_*.log`, per-tick tables there):

| Tier | Mean posterior mass on holding still, all ticks | Share of bird-ticks that held still | Seeds whose action trajectory changed | Songs not the bird's own |
|---|---|---|---|---|
| Simple | 0.577 -> 0.366 | 0.582 -> 0.361 | 20 of 20, all from tick 0 | 702 of 2000 -> 0 |
| Complex (depth 1) | 0.542 -> 0.324 | 0.534 -> 0.326 | 20 of 20, all from tick 0 | 615 of 2000 -> 0 |

In silence at the first step, holding still fell from 0.60 to 0.37 for a t1 bird away from walls (0.5956 ->
0.3707), and from 0.54-0.60 to 0.32-0.37 across the four songs and wall positions (`after_p14_projected.log`).

**Seeded multi-tick runs whose trajectories change** (every Simple, Complex or Resonant run with sampled
actions; the default `rng_seed` is 0, so unseeded runs are fixed-seed runs too): `/labs/meadow` runs with
Simple birds; `meadow_episode_test.exs` (two Simple birds 5 ticks, Complex 1 tick, Resonant 6 ticks);
`issue_29_meadow_history_test.exs` (two Simple birds, 8 ticks); `issue_107_failed_tick_moves_no_world_test.exs`
(Meadow case, two Simple birds); the new 50-tick run in `issue_14_meadow_tiers_test.exs`; the T14e runs
above. `blanket_ci_test.exs` runs Simple birds with `:argmax`, not sampled; it is not counted here, and its
replay assertions compare two runs of the same code. Unchanged: ConvergentBird and `convergent_bearing/1`
runs (Experiments 1, 1 v2 and 2, `bird-meadow-approach.md`). `integration_qa_test.exs`'s "stopping a Meadow in
the middle of a step" selected Complex to make a step slow; the page now ignores that event, so it runs
Convergent birds.
