# Bird Meadow: make approach preferable, then test whether birds find each other

**Status: implemented and run. A shared song was not shown to keep birds closer (section 6).**
Sections 1 to 5 are as written before the run, so "now" in them means before the change.

Date: 2026-12-16. Designed on `claude/fix-bird-meadow` (PR 368, commit 3421b4e); run on
`origin/master` 6aaa9e2, which has the same content.
Code: `apps/agent_plane/lib/agent_plane/bundle_builder/meadow.ex` (`convergent/1`) and
`meadow_offset.ex`.

## 1. What is wrong now

Measured on this base:

1. **No distance.** The hidden state is `partner_bearing` only. After hearing its own
   song from the east, `move_east` has probability 0.098 and `:stay` 0.117. Moving
   toward the partner is scored below both perpendicular moves (0.115).
2. **A bird has no song of its own.** The four `sing_*` actions are identical in G, so
   each has probability 0.117 whatever the bird prefers. The "same song" and
   "different song" arms of Experiment 1 therefore never differed in what was sung.
3. **The birds cannot hear each other at the start.** They start 14 tiles apart and
   hear within 4.

## 2. The model change (revised to the merged verdict, 5.5)

ConvergentBird itself changes. The old direction-only model stays available as
`Meadow.convergent_bearing/1`; the new one is `Meadow.convergent_offset/1`, and
`convergent/1` points at it once the experiment has run.

```
StateSpace  s = (dx, dy) = partner - self, |dx| < W, |dy| < H, != (0,0); +y is south
Obs         silence, or {soft,medium,loud} x {t1..t4} x {N,S,E,W}  (49 outcomes)
A           amp = 1 - (|dx|+|dy|)/d_max: <=0 silent, <=1/3 soft, <=2/3 medium, else loud
            bearing: |dy| >= |dx| gives N/S, else E/W (the world's HearingModel rules)
            A0: inaudible -> silence 1; audible -> preferred song p_sing, else silence
            A  = 0.99 A0 + 0.01/49
Actions     :stay, :move_north/south/east/west, :sing_<preferred>
B           own move s - m with probability 0.97 (stay, sing: unchanged), then the partner
            s + m with probability q in each direction; off-grid or (0,0) is blocked
D           proportional to (W-|dx|)(H-|dy|): two distinct birds placed at random
C           logits 4/3/1 on preferred loud/medium/soft, else 0; log-softmax (unchanged)
Policy      depth 1, temperature 1, sampled. No learning, no precision
Constants   p_sing = q = 1/6; d_max default 5, the page passes the meadow's own d_max
```

`p_sing = q = 1/6` models the partner as choosing uniformly among its six actions. No
parameter was fitted to a convergence result. F and G are computed as before.

`wall_sig` and `self_sang_token` are dropped from the observation: both are independent of
the state and carry no preference. Against the 1000-outcome form the largest
action-probability difference was 2.5e-6 (single decisions after a heard song), and a tick
fell from 790 ms to 330 ms.

**Falsifier for the model change** (a regression test). After one observation of the
preferred song, soft or medium, from each of the four directions, for each of the four
preferred songs:

- P(move toward it) exceeds every other single action by at least 0.02, and
- P(move toward it) exceeds the same value under a flat C by at least 0.02.

If either fails, the change is rejected and the page keeps the old model. Loud (adjacent,
where the move is blocked) is excluded; that exclusion was chosen after seeing single
decisions.

## 3. Experiment (fixed before any multi-tick run of the new model)

**World.** 8x8, `d_max` 5, two birds, 120 ticks, seeds 1 to 30.

**Starts.** Per seed, one ordered pair of tiles drawn uniformly from all pairs at Manhattan
distance 4 (the farthest at which a song is audible). The same pair in every arm.

**Randomness.** Planner seed: `seed` for bird A, `seed + 10_000` for bird B. Start pairs,
scripted actions and replaced bearings come from their own explicitly seeded streams.

| Arm | Bird A | Bird B |
|---|---|---|
| A same song | prefers t1 | prefers t1 |
| B different songs | prefers t1 | prefers t3 |
| C random direction | as A, but a heard bearing is replaced by a random one | same |
| D no preference | as A, with flat C | same |
| E random walk | uniform over `:stay`, 4 moves, `sing_t1` | same |
| F scripted follower | if it hears t1, move toward the bearing; else as E | same |

**Measures**, one value per seed:

- **M1**: mean Manhattan distance over ticks 1 to 120. (Ticks 81 to 120 also reported.)
- **M2**: on ticks where a bird hears its own preferred song soft or medium, (moves toward
  the true bearing - moves away from it) / such ticks, pooled over both birds; 0 if none.

Reported but deciding nothing: final distance, share of ticks within 2 tiles, share of
bird-ticks hearing the own song, and toward / hold / sideways / away shares.

**Test.** One-sided paired sign-flip, 20,000 flips, seed 20261216,
p = (1 + flips at least as large) / 20,001. A gate **passes** if p < 0.025.

**Gates.** G1 = M1(B) - M1(A). G2 = M1(E) - M1(A). G3 = M1(C) - M1(A). G4: M2(A) > 0.
P: M2(A) - M2(D) > 0.

**Validity.** The experiment counts only if M1(E) - M1(F) passes and is at least 1 tile.

**What the page may say.** If invalid, only: "The test could not tell whether birds with a
shared song stay closer." Otherwise one line from each group that applies.

| Closeness (first match) | Sentence |
|---|---|
| G1 and G2 pass, both at least 1 tile | "With a shared song, birds stayed closer." (the only **supported** case) |
| G1 and G2 pass | "With a shared song, birds stayed slightly closer." |
| G2 only | "Birds stayed closer than random movers; sharing a song was not shown to be why." |
| G1 only | "Shared-song birds stayed closer than different-song birds, but were not shown to beat random movers." |
| neither | "A shared song was not shown to keep birds closer." |

- **Size, unless supported:** if the one-sided 95% upper bound of G1 (percentile bootstrap,
  20,000 resamples, same seed) is below 1: "A shared song did not bring them a full tile
  closer." Otherwise: "This test could not rule out a gain of a tile or more."
- **Direction:** G1 to G4 all pass: "Heading toward the song was part of why." G4 passes
  otherwise: "They stepped toward their song more often than away." G4 fails: "They were
  not shown to step toward it more often than away."
- **Preference, if G4 passes:** P passes: "Preferring the song added to that lean."
  Otherwise: "The lean was not shown to need the preference."
- **Always:** the means and sizes; then "8x8, two birds starting 4 apart, 120 ticks,
  30 runs; each assumes one randomly moving partner. Hearing its song 2-4 tiles away,
  stepping toward is the most probable single action, but holding still (stay or sing) is
  more likely."

**Not changed after seeing results:** model, constants, depth, temperature, starts,
measures, gates, wording. A later variant is exploratory and labelled so. A rerun happens
only after a crash, with the same seeds, and is recorded.

**Trace and receipt.** Per tick: positions, actions, heard song, true and supplied bearing,
action probabilities; the distance belief at ticks 1, 60 and 120. Section 6 records the
SHA-256 of the frozen files and of the trace, the command and the versions. The freeze is
self-recorded, not independent proof: nothing is committed without the owner asking.

**What a positive result would not show.** Another bird's different song is uninformative
by design, and the bird is given a correct model of how moving changes distance. It is not
evidence of emergence or of any "resonance".

## 4. Known limits, disclosed and not fixed

- D is not stationary under the partner's motion in B: left alone, the belief drifts to
  uniform offsets (mean distance 7.5, against 5.33 for two random tiles).
- In the world a partner that sang did not move that tick; the model treats the two as
  independent.
- It knows the grid's size, not the walls or its own position; a blocked move is not sensed.
- It assumes exactly one partner, moving at random, and plans one step.
- `sing_<preferred>` has no effect in the bird's own model, so it is exactly as likely as
  `:stay`, and holding still (the two together) stays more likely than stepping toward.
- Approach also appears with a flat C (information gain); arm D measures that.
- Cutting three of the four songs is a change in behaviour: with nine actions the soft
  figure for moving toward would be about 0.14 rather than 0.21.
- There is no need that empties or fills. This is a preference, not a drive.

## 5. Lab-team review

Reviewers are AI agents, each run separately. No person has reviewed this. They saw the
first version of sections 2 to 4; the sections above are the revision that applies the
merged verdict.

### 5.1 Math-Breaker: SIGN-WITH-CHANGES

No reward is added to G; F is equal across policies.

1. The decision rule also passes a bird that never steers: a scripted bird that sings in
   place on hearing its song averages 3.13 tiles against 5.30 for a random walk. Add a
   second condition, P(move toward the heard bearing) − P(move opposite) > 0.
2. Approach appears with flat C (toward 0.180 soft, 0.176–0.178 medium; information gain
   is about a third of the toward-versus-stay gap at soft). Add a flat-C arm and pair the
   single-decision no-go against flat C.
3. At loud the stated effect is false. Restate it for distance 2–4 and say the exclusion
   was chosen after seeing single decisions.
4. `sing_<own>` is a clone of `:stay`, so its rate comes from the length of the action
   list. Say "more than any other single action".
5. Disclose or fix: D is not stationary under the partner's B (the walk settles to uniform
   offsets, mean distance 7.5 against 5.33); a partner that sang did not move that tick.
6. Fix planner and scripted-arm seeds in the packet.

Optional: splitting alpha is unnecessary when both comparisons must pass; the follower's
p = 1 does not show power at the model's effect size.

### 5.2 Systems Architect: SIGN-WITH-CHANGES

1. Add opt-in `Meadow.convergent_offset/1` and `offset_states/2`; leave `convergent/1`.
2. `:d_max` option (default 5; the 4×4 meadow uses 7). `p_sing`, `q`, leak are constants.
3. New `AgentPlane.MeadowHeardObsAdapter` that raises on unsupported triples;
   `build_c_heard/2`.
4. Gate test pinning `convergent/1`, `simple/1`, `complex/1`, `resonant/1` posteriors from
   3421b4e to within 1e-12.
5. Shape, column-sum, action-list, transition-direction, `HearingModel` agreement, adapter
   and seed-forwarding tests.
6. New five-arm experiment file; no untagged test runs the new bundle past one tick.
7. Typed spec in this packet; define how a seed that never hears counts; the page's model
   switches only if the result is "supported".
8. Module docs; `OPS.md` when the page switches.

### 5.3 Experimentalist: SIGN-WITH-CHANGES

Scripted memoryless birds (not the model), 30 seeds: a lean toward the song of p = 0.21
gains 0.07 tiles and passes the distance gate 2.5% of the time; 80% power needs a gain of
about 1.4 tiles.

1. Commit the design, harness and analysis before any multi-tick run of the new model.
   Debug only with scripted birds and `convergent/1`. Only full scale prints a verdict.
2. 200 seeds × 120 ticks (owner to approve), first 30 also reported. M1: per-seed mean
   distance, ticks 1–120. M2: per-seed (toward − away) / heard, own song soft or medium,
   against the true bearing; 0 if never heard.
3. Arms: A same; B different; C same with the heard bearing replaced by a random one;
   D same with flat C; E random walk over the six actions; F scripted follower.
4. One-sided paired sign-flip, 20,000 flips, seed 20261216, p < 0.025 each.
   G1 = M1(B) − M1(A); G2 = M1(E) − M1(A); G3 = M1(C) − M1(A); G4 = M2(A) > 0.
   "Pass" is p < 0.025; "large" is pass and at least 1.0 tile. Valid only if F vs E is large.
5. First match decides the page wording: invalid → "The test could not tell." G1–G3 large
   and G4 → "With a shared song, birds stayed closer by heading toward it." G1–G4 pass →
   "Birds stayed slightly closer by heading toward it." G1, G2 pass → "Birds stayed closer;
   heading toward the song was not shown to be why." G4 → "Birds lean toward the song; they
   were not shown to stay closer." Otherwise → "Neither approach nor closeness was shown."
   Give N and means; say the partner model is built in; do not say "find each other".
6. G4 failing rejects the approach claim. Report G2's one-sided 95% upper bound; below 1.0
   the page adds that a shared song does not bring them a tile closer.
7. Credit the preference only if M2(A) − M2(D) passes.
8. Per-tick trace (positions, actions, heard song, true and supplied bearing, action
   probabilities, distance belief at ticks 1, 60, 120) and a receipt in section 6.

Disagrees with 5.1 (toward-minus-away is not sufficient, hence arm C) and with 5.2 (run the
arms from `experiment_one_test.exs`; report on the page under every outcome).

### 5.4 Embodiment Designer: SIGN-WITH-CHANGES

No internal variable empties or fills: this is a preference, not a need.

1. Holding still (`:stay` + `sing_t1`: 0.330 soft, about 0.34 medium) stays more likely
   than stepping toward (0.212, about 0.20). Say "the most probable single action; holding
   still remains more likely."
2. Present the action cut as a change in behaviour: with nine actions, toward would be
   about 0.14 and holding about 0.55.
3. Test: `sing_<own>` equals `:stay`; adding clones leaves toward/sideways/away ratios.
4. Report toward/hold/sideways/away shares per arm (secondary).
5. Say "the song it prefers, sung by another bird". No "wants", "seeks", "calls", "feels".
6. No "stay together" or "pair up".
7. Page text describes the model Start actually runs; scope to 8×8, two birds starting
   4 apart, 120 ticks.

Sides with 5.3 on 5.2's two points, keeping 5.2's rule that the page's model switches only
if "supported".

### 5.5 Merged verdict (AIF Core Theorist): SIGN-WITH-CHANGES

The conflicts were settled as follows. Sections 2 to 4 are the result.

- **Change ConvergentBird itself** (drops 5.2's "leave `convergent/1`"): the task requires
  that it can prefer approach. The old model is kept as `convergent_bearing/1`.
- **The page runs the new model under every experimental outcome**, and keeps the old one
  only if the single-decision falsifier fails (drops 5.2's and 5.4's "only if supported").
- **30 seeds decide**, as the owner specified; 200 only with the owner's approval before the
  freeze (weakens 5.3). A small effect will probably go undetected.
- **5.3's wording table was corrected**: it could deny closeness that had been shown against
  one comparator, downgraded a large gain on a small G3, bounded the shared-song gain with
  G2 instead of G1, and called a failed G4 a rejection.
- **Both model errors are disclosed, not fixed**: a fix would be an unreviewed model.
- **New:** the page must pass `d_max`, or the model is wrong on the 4×4 meadow (`d_max` 7).

Ship gate: the posteriors of the other tiers and of `convergent_bearing` pinned to 3421b4e
(1e-12); `:stay` equals singing and extra clones preserve the movement ratios; shapes,
column sums, `HearingModel` agreement, adapter and seed tests; debug the harness only with
scripted and bearing birds; hash the frozen files and show the hashes before the run; run
once at full scale; then point `convergent/1` at the new model and update page and docs.

## 6. Result (run 2026-12-17 UTC, 30 seeds × 120 ticks)

**A shared song was not shown to keep birds closer.** The positive control passed, so the
test could have detected a gain. This is not evidence of no effect: a gain of a tile or
more is not ruled out. Nothing in the design was changed during or after the run.

| Arm | M1: mean distance | Ticks 81–120 | Final | Within 2 | M2 | Toward / hold / sideways / away |
|---|---|---|---|---|---|---|
| A same song | 4.66 | 4.56 | 3.87 | 0.239 | 0.068 | 0.202 / 0.346 / 0.313 / 0.138 |
| B different songs | 5.15 | 5.42 | 5.40 | 0.164 | 0 | none heard |
| C random direction | 5.00 | 5.63 | 5.70 | 0.173 | −0.021 | 0.164 / 0.366 / 0.299 / 0.170 |
| D flat C | 4.92 | 5.33 | 6.57 | 0.196 | 0.020 | 0.167 / 0.324 / 0.346 / 0.163 |
| E random walk | 5.27 | 5.68 | 5.27 | 0.147 | −0.061 | 0.169 / 0.358 / 0.307 / 0.166 |
| F scripted follower | 3.99 | 4.57 | 4.00 | 0.391 | 1.0 | 1.0 / 0 / 0 / 0 |

Ticks 81–120, final distance and share within 2 decide nothing.

| Gate | Mean difference | p | Passes (p < 0.025) | One-sided 95% upper bound |
|---|---|---|---|---|
| Valid: E − F (tiles) | 1.28 | 0.00005 | yes, at least 1 | 1.59 |
| G1: B − A (tiles) | 0.49 | 0.084 | no | 1.06 |
| G2: E − A (tiles) | 0.62 | 0.065 | no | 1.27 |
| G3: C − A (tiles) | 0.34 | 0.149 | no | 0.86 |
| G4: M2(A) > 0 | 0.068 | 0.013 | yes | 0.115 |
| P: M2(A) − M2(D) | 0.047 | 0.163 | no | 0.123 |

**Sentences the gates give:** "A shared song was not shown to keep birds closer. This test
could not rule out a gain of a tile or more. They stepped toward their song more often than
away. The lean was not shown to need the preference."

**Reading.**

- On ticks where a bird heard its song 2–4 tiles away it stepped toward it 20% of the time
  and away 14%, close to the single-decision figures (about 0.21 and 0.13).
- That lean is small, and a bird with no preference was not shown to lean less.
- The distance gaps point the hypothesised way but did not pass. Seeds 31 onwards have not
  been run; a larger run on them with nothing changed would be a fair confirmation.

**The earlier comparison on this page was uninformative.** At 6aaa9e2 the page and the test
reported 5.27 tiles for the same song against 5.2 for different songs. Each bird sang all
four songs equally often whatever it preferred, so those arms could not have differed.

**Per-seed M1, seeds 1 to 30.**

```
A 5.742 6.325 4.692 6.367 3.033 2.933 5.8 3.083 4.825 2.525 2.367 3.492 5.0 2.7 5.442 4.992 5.633 4.458 8.05 3.833 4.558 6.708 6.542 6.958 4.7 2.95 3.842 4.3 4.167 3.683
B 5.367 4.783 6.617 4.65 7.183 3.342 4.308 8.242 6.358 3.383 5.158 6.008 3.65 4.325 5.975 3.758 4.75 5.525 6.383 2.608 3.458 6.408 6.05 5.933 3.717 6.575 6.517 4.45 5.35 3.517
C 3.958 6.008 3.517 4.292 6.108 4.817 5.017 4.025 7.375 4.175 5.133 5.342 3.092 3.692 7.292 4.692 5.275 5.033 6.925 5.392 7.083 3.775 5.708 3.583 5.7 4.175 5.933 6.083 3.608 3.075
D 4.767 7.517 5.275 5.817 5.433 5.042 4.858 3.158 5.408 3.892 5.958 3.55 5.125 3.233 4.292 5.117 4.333 6.708 5.233 4.867 5.275 5.508 4.667 3.325 3.333 4.967 4.917 6.533 3.642 5.908
E 4.9 3.483 6.075 5.758 7.417 2.925 8.858 4.458 5.183 4.142 6.358 7.892 4.875 5.458 5.475 3.4 5.083 6.383 5.667 3.875 2.55 4.725 3.883 3.9 5.617 4.125 5.542 6.742 6.158 7.242
F 4.217 2.2 2.267 4.483 5.8 2.733 8.267 3.325 3.133 2.383 4.092 4.808 2.725 4.683 4.775 3.183 2.725 4.392 4.9 2.783 3.467 4.717 2.6 2.417 6.058 3.808 3.7 5.1 3.758 6.125
```

**Per-seed M2, seeds 1 to 30** (B is 0 everywhere, F is 1 everywhere).

```
A -0.2 0.125 0.091 0.5 0.088 0.161 0.158 -0.03 0.0 0.167 0.148 0.037 0.095 0.114 0.273 0.067 -0.25 0.0 0.333 0.143 0.2 -0.2 0.0 0.0 0.105 0.0 0.034 -0.2 0.067 0.0
C -0.071 0.1 0.222 0.176 0.071 0.133 0.0 0.067 -0.143 0.0 0.0 0.0 0.118 -0.042 -0.5 -0.188 -0.333 -0.1 -0.111 -0.25 0.0 -0.086 -0.071 0.067 0.5 0.043 -0.111 0.0 -0.053 -0.065
D 0.091 0.333 0.214 -0.071 0.308 0.176 0.0 -0.048 0.5 0.087 -0.273 0.045 -0.077 0.034 -0.15 -0.15 -0.037 0.3 0.0 -0.2 -0.211 0.0 0.077 0.25 -0.042 0.0 -0.267 -0.222 -0.056 0.0
E 0.154 0.1 0.167 -0.063 -0.375 0.154 -1.0 -0.143 0.083 0.227 0.0 0.0 -0.167 -0.294 -0.133 0.091 0.0 -0.2 0.0 0.0 0.135 0.05 0.083 0.08 -0.222 -0.063 -0.167 0.0 -0.143 -0.2
```

### Receipt (self-recorded)

Command, from `active_inference/`:

```
MEADOW_EXPERIMENT_SCALE=full mix test apps/workbench_web/test/integration/meadow/experiment_one_test.exs --include slow_experiment
```

Base commit 6aaa9e2 plus the uncommitted change; jido d74955a; Elixir 1.20.4, OTP 29;
16 schedulers; 2736 s. Trace (43,200 rows, not committed) SHA-256
`30d0145128c4906aabd5938b0dd41e0171133bdc71bd54b0997358bffefa4b83`.

Frozen before the run, and unchanged when it ended (SHA-256, carriage returns removed):

```
17d510e1da6866e688c2f4679356850330620fb1ec05648fe99add832acf890f  agent_plane/lib/agent_plane/bundle_builder/meadow_offset.ex
5d8c726c0f13072175646daaf962157df24cea39fe0e69e50723ce02241c371a  agent_plane/lib/agent_plane/meadow_heard_obs_adapter.ex
d6e3ccae3f4a2d7341f81feb8e998eab78adb3c839f3df2362cdcf57ac0bae82  agent_plane/lib/agent_plane/bundle_builder/meadow.ex
dc23353daf79b6a9df3aa0a92f5bda8b9ff16706fd512d0ed882698956358235  workbench_web/test/integration/meadow/experiment_one_test.exs
282c7244e0b327f26a9cb16da17fca199ae86644cf92087d7c8015e2ba66acec  active_inference_core/lib/active_inference_core/discrete_time.ex
c27a2ca82fdab460b141548c4aca2d4df67fe56661bf80336290531ceead6f55  active_inference_core/lib/active_inference_core/math.ex
2b5b3c6c3b63cbc0d47b3e125d07f106136e321a4837db5ca190b19d754dff49  agent_plane/lib/agent_plane/active_inference_agent.ex
3dcb1044418832b95cebc179728a0dcb9af8b2bf98f65d3bdaca78f9a9913566  agent_plane/lib/agent_plane/actions/perceive.ex
7167760bb309293f1d70f43384facd8a8e26bdec353f0f744ce1589ea28d321a  agent_plane/lib/agent_plane/actions/plan.ex
5d05b59018ab6a4d302b87398623444f5cbdad21220acc7fdd2945c0dcb55fa3  agent_plane/lib/agent_plane/actions/act.ex
27df49e69bfacd9132cb216e102a9cc6073134a47176a1814fc8f2fea3643e65  agent_plane/lib/agent_plane/prior.ex
f8a5550a9400419fa9189f1f5696cae17df8a443a9eb9c74ffdb8a9ce1050aac  world_plane/lib/world_plane/worlds/bird_meadow.ex
c00017e6e9ff11b1e2a839fe5bd922ce70167de6cce67b947a652c934dbb4114  world_plane/lib/world_plane/worlds/bird_meadow/hearing_model.ex
f8f4fab728ba2a0ed6a2efc67558c8af1c03c7ea7e13dfd14b06f55c06bc3820  world_plane/lib/world_plane/worlds/bird_meadow/observation_encoder.ex
4453c6ff50667955afc83dd49331c5bb0efb636c0888c5121863cafdd5081972  docs/decisions/bird-meadow-approach.md (before this section was written)
```

Changed after the run, as planned: `meadow.ex` (`convergent/1` now builds the new model,
and documentation). Changed after the run and not planned, all comments or documentation:
a paragraph in `experiment_one_test.exs` correcting the earlier 5.27 / 5.2 comparison, one
comment in `meadow_offset.ex` and one `@doc` in `meadow_heard_obs_adapter.ex` (the last two
for existing repository tests).

## 7. Confirmation run (written before it started)

The owner asked for a larger run after seeing section 6. So the direction of the first
result was known when this was written; the new seeds' results were not.

- **Seeds 31 to 230** (200 new seeds), judged **on their own**. Seeds 1 to 30 do not count
  toward any gate.
- **Everything else is section 3 unchanged**: model, constants, six arms, start rule,
  120 ticks, M1 and M2, sign-flip test, p < 0.025, the 1-tile threshold, validity check,
  and the table of sentences (with "200 runs" in place of "30 runs").
- **No early stopping and no added seeds.** The harness prints nothing until all 1,200 runs
  are done. A rerun happens only after a crash, with the same seeds, and is recorded.
- **Reported whatever happens:** every gate with its mean, p and upper bound, and the mean
  distance of every arm. Seeds 1 to 230 pooled may be reported as secondary; they decide
  nothing.
- **What it can see.** From the spread in section 6, 200 seeds give about 80% power for a
  gain of roughly 0.4 tiles in G1. A true gain well below that could still be missed.
- **Harness changes:** a seed range, a worker limit and a longer time limit in
  `experiment_one_test.exs`. The model files differ from those that produced section 6 only
  in one comment, one `@doc`, and the documentation and `convergent/1` switch in
  `meadow.ex` (the harness calls `convergent_offset/1` directly). Seeds 1 and 2,
  replayed in all six arms with this code, reproduced the first run's trace exactly
  (2,880 rows).

### Result

Not yet run.
