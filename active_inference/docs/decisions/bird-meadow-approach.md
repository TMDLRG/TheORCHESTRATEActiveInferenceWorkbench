# Bird Meadow: make approach preferable, then test whether birds find each other

**Status: implemented and run twice. 30 seeds did not show that a shared song keeps birds
closer (section 6). A 200-seed confirmation run showed that it does, by about half a tile
(section 7).**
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

### Result (run 2026-12-17 UTC, seeds 31 to 230 × 120 ticks)

**With a shared song, birds stayed slightly closer: about half a tile on average.** Every
gate passed. No distance gain reached 1 tile, so this is not the "supported" case of
section 3. The run finished without a crash or a restart.

| Arm | M1: mean distance | Ticks 81–120 | Final | Within 2 | M2 | Toward / hold / sideways / away |
|---|---|---|---|---|---|---|
| A same song | 4.58 | 4.65 | 4.73 | 0.237 | 0.045 | 0.194 / 0.340 / 0.325 / 0.141 |
| B different songs | 5.08 | 5.27 | 5.15 | 0.168 | 0 | none heard |
| C random direction | 5.05 | 5.27 | 5.37 | 0.171 | −0.011 | 0.163 / 0.350 / 0.329 / 0.159 |
| D flat C | 4.92 | 5.08 | 4.98 | 0.185 | −0.005 | 0.174 / 0.332 / 0.325 / 0.169 |
| E random walk | 5.07 | 5.26 | 5.42 | 0.170 | −0.018 | 0.167 / 0.335 / 0.332 / 0.166 |
| F scripted follower | 3.83 | 3.89 | 3.66 | 0.407 | 0.995 | 1.0 / 0 / 0 / 0 |

Ticks 81–120, final distance and share within 2 decide nothing.

| Gate | Mean difference | p | Passes (p < 0.025) | One-sided 95% upper bound |
|---|---|---|---|---|
| Valid: E − F (tiles) | 1.24 | 0.00005 | yes, at least 1 | 1.35 |
| G1: B − A (tiles) | 0.51 | 0.00005 | yes, below 1 | 0.69 |
| G2: E − A (tiles) | 0.49 | 0.0001 | yes, below 1 | 0.71 |
| G3: C − A (tiles) | 0.48 | 0.00005 | yes, below 1 | 0.66 |
| G4: M2(A) > 0 | 0.045 | 0.0002 | yes | 0.064 |
| P: M2(A) − M2(D) | 0.051 | 0.0005 | yes | 0.076 |

0.00005 is the smallest p that 20,000 flips can give.

**Sentences the gates give:** "With a shared song, birds stayed slightly closer. A shared
song did not bring them a full tile closer. Heading toward the song was part of why.
Preferring the song added to that lean."

**Reading.**

- Section 6 stands as the result of its own 30 seeds: the gap it measured (0.49) was about
  the same, but 30 seeds were too few to pass. This run had enough.
- The effect is modest. Shared-song birds spent 24% of ticks within 2 tiles of each other;
  random movers spent 17%. So seeing two birds together on one run says little by itself.
- They did not gather and stay: their distance in the last 40 ticks (4.65) was no smaller
  than their average over the run, and above the 4 tiles they started at.
- What section 3 says a positive result would not show still holds: the bird is given its
  model of how moving changes distance, and a different song is uninformative by design.
  This is not evidence of emergence or "resonance".
- It covers 8×8, two birds starting 4 apart and 120 ticks only.

**Secondary: seeds 1 to 230 pooled** (decides nothing; it includes the seeds that prompted
this run). Mean M1: A 4.59, B 5.09, C 5.04, D 4.92, E 5.09, F 3.85. G1 0.50, G2 0.51,
G3 0.46 tiles; G4 0.048; P 0.050; valid 1.24; every p at most 0.0004.

**Check.** A separate script recomputed M1 and M2 from the positions and actions in the
trace, not from the harness's own figures, with its own random flips. All means and bounds
agree to within 0.003, and every gate passes.

**Per-seed M1, seeds 31 to 230** (20 per line).

```
A 4.808 3.075 5.875 5.875 3.417 2.867 3.6 3.967 6.5 2.942 6.117 3.758 3.475 4.367 6.158 3.067 5.467 3.725 5.975 3.258
  3.05 4.883 6.058 5.283 4.042 6.083 4.542 4.083 4.267 2.608 4.342 4.342 3.7 6.858 3.342 5.358 3.95 4.775 3.342 4.167
  4.308 5.275 5.342 2.983 2.967 7.15 4.167 3.867 5.575 5.208 6.358 4.783 3.858 2.992 3.875 6.392 3.475 4.192 3.733 5.533
  3.233 2.683 3.708 3.55 2.375 3.742 5.842 3.217 6.717 7.808 6.392 4.708 3.983 3.0 4.025 3.792 3.95 6.783 6.283 4.667
  4.558 3.65 3.192 5.792 6.417 5.675 5.942 4.525 3.958 3.842 4.817 3.775 3.542 5.383 4.433 3.675 3.55 4.425 4.35 4.267
  3.317 4.3 5.025 4.383 2.075 3.908 5.692 3.333 3.242 5.192 4.242 3.358 3.575 3.725 6.825 5.458 5.817 3.275 5.7 5.142
  4.908 3.183 5.692 5.383 5.317 5.883 5.442 7.375 3.442 4.342 7.0 5.758 5.342 3.508 6.75 2.65 5.283 6.158 3.692 3.917
  6.433 4.358 7.733 6.067 3.933 5.7 4.15 4.958 5.117 5.833 4.883 4.65 6.075 3.8 4.7 4.292 4.808 3.717 3.725 3.267
  2.7 4.25 5.4 5.967 4.333 3.708 4.433 3.267 6.242 4.683 3.858 7.225 7.367 4.508 3.575 4.383 5.583 2.858 5.975 5.317
  3.992 4.675 4.842 5.45 4.025 8.25 3.792 7.3 4.233 3.958 2.517 2.717 2.483 2.442 2.842 2.233 4.283 5.467 3.508 3.875
B 6.233 5.6 3.683 4.2 5.458 4.742 7.592 5.842 6.4 4.15 4.258 3.975 4.142 3.3 6.117 5.075 3.283 4.158 7.008 4.658
  3.2 5.408 7.392 6.592 4.008 4.508 5.033 4.283 5.583 4.008 3.975 5.758 4.508 4.217 6.642 3.058 4.8 6.333 5.908 7.725
  6.075 4.65 4.792 4.167 3.433 4.742 6.542 5.167 6.15 7.867 6.592 3.292 3.842 8.217 4.475 6.117 5.45 3.725 5.733 7.508
  5.292 4.908 4.758 4.483 4.717 3.592 5.317 5.733 4.475 6.008 5.708 4.508 6.258 5.625 4.525 5.683 4.925 3.458 4.3 5.208
  4.433 5.35 4.733 4.975 4.392 4.758 2.808 5.008 4.242 4.108 4.283 3.45 4.883 4.733 3.708 4.742 5.6 3.4 4.1 8.275
  3.608 4.783 5.675 3.642 4.225 4.225 6.442 5.2 3.267 6.7 5.033 5.758 5.233 3.908 6.033 5.425 4.242 4.608 6.667 3.225
  4.858 4.967 6.517 6.192 4.542 4.275 8.758 7.375 4.883 3.833 7.158 6.142 5.025 5.392 4.367 5.742 4.542 3.933 3.4 5.15
  6.433 5.55 6.558 2.992 4.45 5.692 3.358 6.033 4.975 4.008 6.033 6.383 4.817 6.3 6.8 3.608 6.142 4.442 2.867 6.517
  5.8 5.483 7.225 5.817 5.892 5.658 5.142 5.758 7.108 5.083 4.983 6.65 3.992 4.442 4.417 4.458 4.108 4.008 8.2 2.933
  2.85 7.258 4.367 3.542 5.183 4.833 4.933 7.592 3.608 6.592 4.15 4.6 3.892 4.117 4.55 6.092 5.242 5.15 4.183 4.275
C 5.2 4.4 5.167 4.517 5.317 5.65 4.667 5.475 2.842 5.667 5.925 3.375 4.867 3.775 5.808 5.642 7.475 4.075 4.933 6.883
  3.6 3.9 7.683 4.85 6.133 6.117 4.675 6.3 5.267 4.692 4.442 4.658 5.95 5.3 5.492 3.533 5.25 5.725 6.167 7.775
  3.417 4.533 6.025 6.292 5.167 2.95 6.742 5.242 5.492 5.2 6.3 4.392 3.8 4.283 6.25 3.225 6.292 9.3 4.533 5.417
  4.042 6.592 3.992 5.583 5.092 3.917 5.583 2.767 4.867 5.075 3.633 4.358 4.95 5.442 4.15 5.417 5.125 6.125 3.5 6.333
  5.892 3.417 4.367 4.933 6.458 5.183 4.558 4.0 4.383 3.492 4.392 4.567 3.842 2.758 5.767 5.792 3.175 4.433 4.0 4.208
  4.575 5.542 6.2 4.808 6.733 4.492 5.867 5.3 4.775 3.158 6.067 5.708 6.2 3.908 5.65 6.217 6.133 4.375 3.858 5.758
  6.55 3.792 5.883 4.45 5.925 4.008 4.517 7.375 4.983 4.325 7.058 4.6 5.742 5.292 7.367 4.842 6.25 4.058 3.542 5.867
  6.417 5.633 7.158 4.992 3.908 5.917 4.875 3.05 4.675 6.367 8.208 5.7 5.5 5.383 4.575 4.117 6.308 2.375 3.642 3.325
  4.917 3.675 6.95 4.958 3.492 5.825 3.55 5.517 7.517 6.217 4.992 7.158 5.475 5.208 3.775 4.625 5.183 5.975 3.9 6.267
  4.358 4.642 2.692 4.242 3.717 4.033 5.817 7.125 4.3 3.592 6.133 4.875 4.092 3.892 5.05 4.325 6.392 4.425 3.308 4.008
D 8.642 4.142 3.092 5.333 5.5 4.333 4.25 6.283 6.4 4.717 3.683 5.658 4.442 5.342 5.642 6.1 4.367 3.875 4.725 3.733
  5.325 4.483 5.175 3.842 4.8 7.625 5.7 6.958 4.492 5.833 4.075 6.842 5.917 5.767 4.333 6.808 8.533 4.542 3.492 6.033
  5.167 6.425 5.6 5.892 7.317 5.175 4.817 6.558 5.3 5.517 5.517 5.775 2.508 3.867 3.858 5.692 6.775 2.583 3.833 4.167
  4.492 4.292 5.0 4.567 4.0 5.0 5.908 4.75 5.817 3.733 3.517 3.592 4.383 4.067 4.842 3.433 6.142 5.85 5.775 4.45
  3.725 4.275 3.092 7.092 4.342 4.017 3.15 2.992 3.5 4.117 3.458 3.308 4.358 6.108 4.125 4.8 4.525 3.417 5.617 6.8
  5.425 3.042 2.608 4.567 5.65 3.208 2.742 6.783 7.667 7.775 4.6 3.783 5.608 4.925 5.475 6.225 3.242 5.0 4.842 4.942
  4.258 4.492 6.958 5.783 4.542 4.917 4.742 6.275 3.475 4.292 7.842 5.867 4.3 4.042 5.367 3.692 3.733 5.158 3.925 6.45
  6.967 5.858 6.825 4.417 3.667 4.008 5.358 3.175 4.633 3.725 4.542 6.8 3.658 5.55 5.117 4.667 3.708 4.625 5.567 2.683
  5.408 3.392 5.358 4.317 4.008 4.783 3.308 6.983 6.642 5.092 5.742 7.367 6.35 4.208 4.9 7.383 2.925 5.7 5.083 6.625
  3.558 4.55 5.058 4.392 6.45 4.825 4.65 5.975 5.55 4.2 3.742 2.992 2.675 4.692 6.267 3.458 4.875 5.1 2.733 5.333
E 4.192 5.517 4.058 4.358 3.95 4.75 5.758 5.7 4.492 6.175 4.292 3.525 4.633 3.917 6.108 6.267 5.833 3.533 4.5 5.0
  3.558 3.458 5.525 6.525 3.775 4.225 4.558 5.975 5.45 4.633 6.225 7.558 7.217 2.525 4.925 4.583 5.033 4.775 3.558 4.783
  6.075 4.808 3.717 4.158 6.525 5.208 5.992 3.292 2.958 4.508 4.958 5.7 6.367 6.1 6.025 5.192 4.525 3.992 5.033 3.417
  6.4 5.2 4.45 5.417 4.767 3.367 3.758 2.925 7.742 5.475 5.983 5.075 3.883 6.658 4.058 5.533 8.075 4.992 4.4 4.333
  5.583 4.65 5.7 5.8 5.117 5.758 6.467 4.875 2.908 5.933 4.925 4.342 4.958 7.475 5.8 5.625 2.825 3.183 7.133 6.925
  6.042 5.975 3.8 3.683 5.233 5.108 4.475 4.5 6.783 3.9 4.3 4.117 4.675 5.475 7.108 4.708 6.008 5.95 2.9 7.008
  4.817 6.833 4.858 4.442 4.467 4.967 6.142 3.133 4.583 4.592 6.9 5.733 3.333 3.942 5.883 8.483 5.225 3.425 3.983 6.55
  3.192 5.217 4.467 4.258 7.167 4.808 5.3 5.125 3.983 3.3 5.967 7.167 7.625 4.917 7.183 6.267 3.983 5.95 4.767 5.142
  3.325 5.042 8.425 5.358 5.692 4.9 4.792 7.417 4.342 6.075 3.842 4.7 4.367 4.075 4.117 5.017 4.6 3.258 3.942 5.425
  5.8 7.558 5.283 5.058 5.133 2.542 3.592 4.825 3.2 3.6 6.608 5.767 5.933 6.45 4.458 3.375 4.3 6.008 7.717 5.283
F 2.608 4.908 3.267 3.45 2.533 3.608 2.1 2.633 2.475 3.558 3.333 2.992 4.05 2.567 5.533 3.75 4.775 3.125 2.883 3.467
  2.133 2.717 4.692 3.767 3.7 2.508 2.242 5.992 4.583 2.925 5.025 7.825 6.025 2.15 3.567 1.842 4.467 2.642 2.175 2.817
  4.608 3.45 3.175 1.8 2.233 3.808 4.125 2.083 2.65 5.25 4.425 4.683 2.775 3.317 4.925 3.408 1.925 3.517 2.575 3.567
  4.808 2.483 5.025 4.2 2.458 3.333 3.025 1.8 7.683 4.142 4.142 3.183 2.642 3.533 3.783 3.167 8.008 5.125 3.967 3.058
  4.883 3.7 3.0 4.583 4.892 3.358 5.108 3.1 1.533 2.342 2.608 4.817 4.325 6.433 3.583 5.025 2.108 2.267 6.508 6.892
  3.05 3.558 2.583 2.467 3.833 3.017 4.242 3.358 6.217 3.775 3.308 3.367 2.833 4.492 7.458 2.292 6.183 5.908 2.592 4.558
  5.167 6.625 3.917 3.308 2.142 3.525 5.058 2.775 2.242 2.858 6.075 2.617 1.867 2.425 5.742 8.033 2.575 2.292 3.183 5.292
  3.642 2.292 2.6 3.108 7.158 4.192 5.392 4.783 3.042 2.492 3.633 6.958 5.308 3.275 7.117 5.317 3.008 3.875 2.683 3.642
  3.233 3.792 8.425 3.183 2.692 2.108 2.4 7.333 3.742 5.767 2.267 3.65 2.358 3.158 2.308 2.692 4.233 2.242 3.317 4.133
  3.225 3.65 4.567 3.717 3.967 2.508 3.308 4.8 2.592 3.725 6.317 5.817 5.3 6.35 2.842 3.117 3.7 4.067 5.642 3.367
```

**Per-seed M2, seeds 31 to 230** (B is 0 everywhere; F is 1 except seed 193, where it is 0).

```
A 0.033 -0.091 0.2 -0.083 0.0 0.08 0.111 0.091 -0.167 -0.04 0.2 0.056 0.067 0.048 -0.286 0.148 0.0 0.15 -0.333 0.032
  0.13 0.0 -0.077 -0.143 0.095 0.4 0.25 -0.125 0.083 0.0 0.063 -0.095 -0.038 0.0 0.107 -0.1 0.0 0.125 0.3 0.045
  -0.043 -0.133 0.294 0.24 0.154 -0.308 0.053 -0.16 0.0 0.067 0.25 -0.059 0.04 0.071 0.043 0.077 0.0 0.222 0.0 0.083
  -0.15 0.167 -0.038 0.12 0.294 -0.053 -0.071 -0.038 0.0 0.0 -0.286 0.111 -0.1 -0.074 0.333 0.043 0.077 -0.333 0.0 0.056
  -0.067 0.0 0.24 0.1 0.0 0.182 0.15 -0.125 -0.032 0.357 0.0 -0.1 0.15 -0.118 0.238 0.125 0.273 -0.067 0.045 0.136
  0.273 0.19 0.063 0.0 0.105 0.036 -0.25 -0.056 0.125 0.0 0.0 0.235 0.19 0.03 -0.5 0.077 -0.2 0.03 -0.083 0.0
  0.231 -0.071 -0.2 -0.043 -0.067 0.429 0.2 0.0 0.067 0.107 0.167 -0.143 0.25 0.074 -0.333 0.12 -0.19 0.267 0.08 0.0
  0.286 0.0 0.0 0.167 0.259 0.5 0.125 -0.167 -0.158 0.2 0.118 0.214 0.133 0.053 -0.067 -0.067 0.429 0.08 0.125 0.15
  0.28 0.217 -0.091 0.143 0.294 0.056 0.1 0.167 -0.167 0.2 0.125 -0.2 0.333 -0.067 0.118 0.053 -0.167 0.0 0.0 0.053
  -0.061 0.111 0.083 0.0 0.143 0.5 -0.13 -0.5 -0.05 0.0 0.03 0.148 -0.105 0.0 -0.045 0.121 0.0 0.0 -0.083 0.211
C 0.154 -0.067 -0.091 0.2 -0.308 -0.182 -0.118 -0.167 0.034 -0.25 0.182 0.042 0.222 0.133 0.444 0.0 0.0 0.063 0.211 0.0
  0.043 0.174 0.0 -0.143 -0.111 -0.357 0.067 0.105 0.111 -0.12 -0.133 0.111 0.4 0.067 0.0 0.13 0.154 0.0 0.0 0.0
  -0.037 -0.087 -0.2 0.2 -0.059 0.0 0.167 0.235 0.1 0.0 0.091 -0.24 -0.048 0.105 0.2 0.088 -0.077 0.0 0.2 -0.348
  0.087 -0.4 0.118 0.0 0.0 0.0 0.111 0.063 0.0 -0.037 -0.125 -0.19 0.211 -0.2 0.1 0.385 0.091 -0.083 0.231 -0.167
  0.222 0.05 0.091 -0.059 0.0 -0.048 -0.067 0.05 0.0 -0.2 -0.038 -0.077 -0.071 0.0 0.111 0.0 -0.16 -0.071 -0.273 0.222
  -0.167 -0.273 0.167 -0.091 -0.222 0.143 -0.231 -0.071 0.2 -0.074 -0.071 -0.143 0.1 -0.04 0.0 0.0 0.0 0.0 -0.059 0.091
  -0.667 0.133 -0.176 -0.25 -0.048 -0.091 0.19 0.0 0.5 0.053 0.0 -0.087 -0.308 0.167 -0.25 0.0 -0.8 0.091 0.083 0.0
  -0.077 0.0 0.2 0.133 0.125 -0.25 0.042 0.103 0.133 -0.2 -0.25 -0.167 0.154 -0.333 -0.045 0.0 0.1 0.176 0.111 0.103
  0.111 -0.077 -0.143 -0.059 0.0 -0.25 -0.087 0.0 0.0 -0.083 0.0 -0.5 0.071 -0.286 0.045 -0.25 -0.071 0.111 0.04 0.125
  -0.042 0.053 0.235 -0.125 0.05 0.105 -0.133 0.25 0.19 0.059 0.182 0.0 0.043 -0.118 0.0 -0.143 -0.375 -0.037 -0.028 -0.038
D 0.0 0.103 0.077 -0.111 -0.174 -0.103 -0.273 0.143 0.0 -0.1 0.0 -0.111 -0.056 0.0 -0.176 0.077 0.13 0.0 0.0 0.0
  -0.267 0.0 0.0 0.111 0.059 0.333 -0.067 0.167 0.0 0.0 0.125 0.083 -0.133 0.556 0.071 -0.333 0.0 0.043 0.03 0.083
  -0.05 -0.222 -0.267 -0.375 0.5 0.063 0.045 -0.25 -0.1 -0.067 -0.1 -0.118 0.0 -0.125 -0.067 -0.2 0.2 0.125 0.05 0.048
  -0.05 0.063 -0.154 0.0 -0.067 0.143 -0.071 0.0 0.111 0.19 0.182 0.286 -0.077 0.158 -0.167 -0.107 0.0 -0.111 0.0 -0.111
  -0.2 0.0 0.143 0.0 0.077 -0.077 -0.045 0.042 0.136 0.091 0.125 0.133 0.125 0.0 -0.421 0.125 -0.111 0.0 0.111 -0.25
  0.059 0.125 0.0 -0.2 -0.188 -0.136 0.25 0.167 0.0 0.0 -0.143 0.0 0.0 0.0 -0.333 -0.091 -0.032 0.0 0.056 0.105
  0.074 0.063 -0.25 -0.1 0.091 -0.167 0.043 0.182 0.0 0.211 0.5 -0.333 0.167 0.0 0.0 -0.067 0.261 0.0 0.148 0.0
  -0.333 -0.091 -0.667 0.0 0.0 0.08 0.087 -0.04 0.063 -0.074 0.038 0.083 0.238 -0.05 -0.389 0.0 0.105 0.067 0.091 -0.125
  0.167 0.174 -0.333 0.05 0.048 0.059 -0.043 0.0 0.083 0.0 -0.211 -0.25 -0.286 -0.077 -0.063 0.0 0.138 -0.25 0.071 -0.125
  -0.038 0.091 0.154 0.16 0.0 0.2 -0.143 0.1 0.0 0.211 -0.04 0.1 -0.179 -0.083 0.0 0.065 0.133 0.056 -0.067 -0.045
E -0.16 0.125 0.111 -0.043 0.0 -0.083 -0.125 0.333 0.0 0.071 -0.048 -0.033 0.063 0.056 0.105 -0.273 -0.188 -0.105 0.0 0.176
  0.0 -0.083 -0.063 0.25 0.0 0.136 -0.067 -0.143 0.0 0.059 -0.333 0.167 0.0 0.125 0.0 0.136 -0.133 -0.188 0.185 0.0
  0.0 -0.063 0.071 0.278 -0.231 -0.125 0.071 -0.038 0.05 -0.053 -0.053 -0.25 -0.333 0.091 0.0 0.0 0.0 -0.077 -0.067 0.083
  0.083 0.091 0.05 0.067 -0.056 0.192 0.111 -0.167 0.0 0.0 0.0 0.25 0.167 -0.25 0.154 0.091 0.0 0.0 0.0 0.05
  0.182 -0.091 0.286 0.182 -0.038 -0.231 0.0 -0.091 0.179 -0.167 0.111 -0.238 0.0 0.25 -0.167 -0.231 -0.091 0.095 -0.857 -1.0
  0.2 -0.167 -0.065 0.0 0.048 0.05 0.0 0.238 -1.0 0.2 0.043 0.0 -0.105 0.067 -0.125 0.0 -0.444 -0.2 0.12 -0.333
  -0.143 0.667 0.053 0.0 -0.188 0.095 0.071 -0.045 -0.091 -0.095 0.0 -0.083 -0.033 -0.174 0.25 0.0 -0.19 -0.069 0.0 -1.0
  0.158 0.0 0.118 -0.095 1.0 0.056 -0.182 -0.143 0.105 0.0 -0.273 -0.25 0.0 -0.091 0.0 0.077 0.077 -0.125 -0.067 0.059
  0.148 -0.125 0.0 -0.059 -0.091 -0.091 -0.059 0.0 0.167 -0.111 0.0 -0.077 -0.231 -0.222 0.174 0.182 0.067 0.158 -0.211 0.0
  -0.333 -0.125 0.133 0.455 0.0 0.103 0.15 0.111 0.077 0.0 0.0 -0.125 0.0 0.143 0.0 0.2 0.0 -0.231 0.0 -0.111
```

### Receipt (self-recorded)

Command, from `active_inference/`:

```
MEADOW_EXPERIMENT_SCALE=confirm MEADOW_EXPERIMENT_WORKERS=13 mix test apps/workbench_web/test/integration/meadow/experiment_one_test.exs --include slow_experiment
```

Commit 09ab40a, pushed before the start, with a clean working tree at the end; jido
d74955a; Elixir 1.20.4, OTP 29; started 2026-12-17T01:20:46Z; 17,569 s. Trace (288,000
rows, not committed) SHA-256
`0fe6cd208abf5065e247e75c467af7a74a45c404c1eee9c07324724e95113c5b`.
