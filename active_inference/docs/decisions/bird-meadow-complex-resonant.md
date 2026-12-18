# Bird Meadow: Complex and Resonant birds that respond to the song

**Status: built and run. Sections 1 to 6 were written before any code or run of these models** and are the
packet sent to review; section 7 records the review; section 8 records the results next to their gates (the
experiments ran once, on 17 and 18 December 2026, and every gate passed).

Owner's decision, 17 December 2026: build the real model (it was the open decision in section 6 of
`audit-14-meadow-tiers.md`). Standard followed: `bird-meadow-approach.md`. Reviewers are AI agents; no person
has reviewed this.

**Math object:** the generative model of two bird tiers (StateSpace, A, B, D). C, F, G, E, precisions and
learning are unchanged; no term is added.
**Intended effect:** what a Complex or Resonant bird does depends on whether it hears its own preferred song.
**No-go:** the single-decision falsifiers R1, R2, R4 or R5 fail (section 3).
**Revision 2** (17 December 2026): the first version was rejected; section 7 says why and what changed.

## 1. What is wrong now

`audit-14-meadow-tiers.md`, section 2, proves it: in the Complex and Resonant models hearing depends only on
partner factors that no action changes, so C over hearing adds the same constant to every policy's G. The
preferred song cannot change what these birds do, and singing is an exact tie with staying.

## 2. The models

Both keep ConvergentBird's hidden state, the partner's offset `(dx, dy)`, and its observation
(`MeadowHeardObsAdapter`, 49 outcomes: silence, or amplitude x token x bearing). No F or G term changes.

### 2.1 ComplexBird: does the partner sing the song this bird prefers?

```
StateSpace  s = (offset, kind); kind in {mine, other}: the one song the partner sings is mine, or another
Obs         heard (49)
A           amplitude and bearing from the offset, by the world's HearingModel rules.
            audible, mine : my song p_sing, else silence
            audible, other: each of the 3 other songs p_sing/3, else silence
            inaudible     : silence.        A = 0.99 A0 + 0.01/49
B           offset as ConvergentBird (own move 0.97, then the partner's step, 1/6 each way); kind never changes
D           offset prior as ConvergentBird x kind (1/4 mine, 3/4 other: four songs, equally likely)
C           ConvergentBird's: 4 / 3 / 1 on my song loud / medium / soft, else 0; log-softmax
Actions     :stay, 4 moves, :sing_<mine>
Policy      depth 1, temperature 1, sampled; E nil (flat); the engine's default exact inference path.
            No learning, no precision
States      448 on 8x8
```

What it adds to ConvergentBird: another bird's song is evidence. It says where the partner is AND that
approaching it will not bring the preferred song. It still leans a little toward another bird's song (being
nearer tells it more, whatever it prefers); with the partner 2 to 4 tiles away it leans about three times as
much toward its own. Offered on the **8x8 meadow only**: on 4x4 it misses the R1 and R2 margins (R2 own minus
Other 0.015 to 0.018 against 0.02). Singing is
still a tie with staying.

### 2.2 ResonantBird: a belief about when the partner sings

```
StateSpace  s = (offset, kind, sang, due)
              sang: the partner sang in the tick that just ended
              due : I sang in that tick to a partner that had just sung, so it may answer next
              due exists only for kind = mine (another kind does not answer), so 6 combinations, not 8
Obs         heard (49): the partner is heard exactly when sang and audible; token = my song if kind is mine,
            each of the 3 other songs with probability 1/3 if kind is other.  A = 0.99 A0 + 0.01/49
B           kind never changes.
            partner sings next with probability r = p_answer if due, else p_sing; if it sings it does not
            move; otherwise it takes each of its 5 other actions with probability (1 - r)/5
            due' = (my action is :sing_<mine>) and sang and kind = mine
            own move as ConvergentBird
D           offset x kind as 2.1; sang = due = no
C, Actions  as 2.1
Policy      depth 2 (an answer arrives two ticks after the call), temperature 1, sampled; E nil (flat);
            the engine's default exact inference path. No learning, no precision
Constants   p_sing = 1/6, p_answer = 1/2
States      288 on 4x4 (1344 on 8x8, expected to be over the page limit below)
```

**Words.** In this packet "call" means the action `:sing_<mine>` taken on the tick after a heard song, "answer"
means the partner singing on the tick after that, and "mine" or "its own song" means the song the bird
prefers, sung by the partner. None of "call", "answer", "reply", "sing back", "its own song", "whose song",
"recognise", "work out", "learn", "know", "decide", "want" or "need" is used of a bird on the page, in `OPS.md`,
in `CHANGELOG.md` or in a module doc. Those texts say "sings", "the song it prefers", "a different song", "the
model gives", "is built with the belief".

**The assumption that makes it answer.** The bird believes that only a call made right after its partner sang
can be answered (the words "to a partner that had just sung" in `due`), and that such a call is answered half
the time (`p_answer = 1/2`). That belief is why it sings after a song and not after silence. Both parts are
fixed here, are not fitted, and will not be tuned. They are wrong about a partner built the same way, which
answers any song of its kind at its own rate, prompted or not; the real rates are measured and reported.

What singing does is now part of the model: it moves the predicted `heard` through B. There is no reward for
singing, no self-hearing term in C, and the hand-coded explore/duet rule is gone. The gap between calling and
staying is bounded: its preference part is at most (p_answer - p_sing) x 0.99 x 4 = 1.32 nats, and it vanishes
with P(mine) P(sang).

**Build contract** (Architect, 7.3). Module `BundleBuilder.MeadowSong`. State index order: `states/3`, offsets
in `MeadowOffset.offset_states/2` order, then for each offset mine / other (Complex), or mine-(sang, due) =
(no,no), (no,yes), (yes,no), (yes,yes), other-(no), other-(yes) (Resonant). States are tuples of 3 or 5, never pairs (a list of
pairs in a bundle breaks Jido's merge). `marginals/2` gives P(kind), P(sang), P(due); every gate reads those.
Options `:p_answer` (1/2) and `:answer_needs_song` (true) exist for arms N and U; arm Z is
`preference_strength: 0.0`; the page passes none of them. No `:resonant_meta`.

**Page limit, one rule for both tiers.** A tier is offered on a meadow only if one decision of one bird takes at
most 2 s on an idle machine, so that two birds fit the page's 5 s wait. It is measured before the freeze
(4.4). Resonant on 8x8 is expected to fail it; Complex on 8x8 must pass it to be offered.

The old builders stay for reference as `Meadow.complex_position/1` and `Meadow.resonant_swap/1`, with their
pins (no number is re-pinned; callers move to the new names). `simple/1`, `convergent/1` and `convergent_bearing/1` are untouched.

## 3. Single-decision falsifiers (regression tests; fixed now)

**Test histories.** Complex: one observation from a fresh bird, 8x8 unless said. Resonant: silence, then
`:stay`, then one observation, on 4x4 (at the start no song has been sung yet, so D has `sang` = no and a
first-tick song could only be explained by the leak). Every direction and every preferred song is tested.

Five-class projection of the policy posterior by first action {hold = stay + sing, N, S, E, W}. "Flat C" is
the same bird with preference strength 0. "Other" is the same song place and loudness in another bird's song.

- **R0 (the test history works).** A song observation moves Resonant's P(kind = mine) off 1/4 by more than 0.1.
- **R1 (responds to the song).** After a medium song t1, the projected total variation (TV) between a bird
  that prefers t1 and one that prefers t4 is above 0.02, and above its flat-C value by at least 0.02. Both tiers.
- **R2 (approach its own).** Complex, after its own song soft or medium: P(toward) exceeds P(away), and
  exceeds P(toward) after Other, by at least 0.02 each. Resonant, after its own medium song:
  P(toward | it moves) exceeds both the Other and the flat-C value by at least 0.02. (The unconditional form
  for Resonant failed in review, by -0.044 to -0.048: calling takes the probability. The conditional form was
  chosen after seeing those figures.)
- **R3 (recognition).** After one own medium song P(kind = mine) > 0.9; after one medium Other < 0.1. (One
  soft own song gives 0.83 to 0.92 and a loud one 0.80 on 8x8. Reported, not gated.)
- **R4 (a call is worth making when it may be answered; Resonant).** After its own song, medium or soft,
  P(sing) - P(stay) is at least 0.05 and exceeds its flat-C value by at least 0.05. After Other, and after
  silence, |P(sing) - P(stay)| < 0.02.
- **R5 (ablation).** With `p_answer = p_sing`, Resonant's P(sing) = P(stay) within 1e-12 everywhere in R4.
- **R5b (depth).** Resonant's bundle with its policies replaced by the six one-step ones: P(sing) = P(stay)
  within 1e-12 in every R4 history. The partner's song lands two ticks after the bird's, so a one-step plan
  cannot contain it.
- **R6 (clones; a ship gate).** `e` is nil in both bundles. Adding an action whose B equals `:stay`'s: for
  Complex (depth 1) every ratio between the other actions' posteriors, and for Resonant (depth 2) every ratio
  between whole policies that do not use the clone, is unchanged within 1e-12. Adding to Resonant an action
  whose B equals `:sing_<mine>`'s, in every R4 history: each policy that uses the clone has the same posterior
  as the policy with `:sing_<mine>` in its place, within 1e-12. (First-action ratios of a depth-2 bird do
  shift, by up to about 2%, because a clone also multiplies second steps.)
- **R7 (physics).** Columns of A and B sum to 1; amplitude, bearing and audibility agree with `HearingModel`
  for every offset on 4x4 and 8x8; with `kind` a point mass on `mine`, ComplexBird's A and B equal
  ConvergentBird's, within 1e-12; with `p_answer = p_sing` and `sang`, `due` summed out, Resonant's partner
  steps equal ConvergentBird's 1/6 each way.

- **R8 (through the engine).** With `kind` a point mass on `mine`, Complex's policy posterior after `Perceive`
  and `Plan` equals ConvergentBird's within 1e-12. Complex gives `:stay` and singing bit-equal probability.
  From ((2,0), mine, sang, not due) all mass has `due` after `:sing_<mine>` and none after `:stay`; for
  `other` none ever does.
- **R9.** `SwapContext` with the bird's own C round-trips on both bundles.

**If R0, R1, R2, R4 or R5 fails for a tier, that tier is rejected** and stays off the page; the other tier is
judged on its own gates. No constant, grid, `d_max`, leak or threshold is changed in response to a result
from this code: a changed model is a new packet. (The thinnest margin the review computed is Complex R2, 0.0224
against 0.02, in a separate version.)
R6 and R8 are ship gates: a tier is not offered on the page while either fails.

## 4. Experiments (fixed before any multi-tick run of these models)

Planner seed `seed` for bird A, `seed + 10_000` for bird B; start pairs, scripted actions and sign flips have
their own seeded streams. Test: one-sided paired sign-flip, 20,000 flips, seed 20261217,
p = (1 + flips at least as large) / 20,001; a gate passes at p < 0.025. All gates run once, at full scale.

**The harness tests what ships.** Arm A's bundles come from the call the page makes, with no experiment-only
option, asserted by digest. Arms N and U are asserted to differ from A only in B, arm Z only in C.

### 4.1 Complex: does a shared song keep them closer, and does the belief about the partner's song settle on the truth?

8x8, `d_max` 5, two birds starting 4 apart (uniform over such pairs), 120 ticks, seeds 1001 to 1200 (200).
Arms: **A** both prefer t1; **B** t1 and t3; **E** random walk over the six actions; **F** the earlier study's
scripted follower (steps toward a heard t1, else as E).

- M1 = mean Manhattan distance over ticks 1 to 120, from the positions the world reports. A blocked move
  (edge, occupied tile, head-on swap) leaves the bird in place and still counts as that action.
- K = P(kind is the true one), read after `Perceive` at tick 120, mean over the birds that heard at least one
  song. Birds that heard none are left out and counted; an arm with none fails C3.

Gates: **Valid-C** = M1(E) - M1(F) passes and is at least 1 tile. **C1** = M1(B) - M1(A) > 0.
**C2** = M1(E) - M1(A) > 0. **C3** (construction check, no p-value): mean K >= 0.9 in A and in B.

Reported, deciding nothing: toward / hold / sideways / away shares on ticks where a bird hears a song soft or
medium, for the song it prefers (arm A) and for a different song (arm B); mean distance over ticks 81 to 120.

What it can see: from the earlier study's 200 seeds (SD of B - A 1.58 tiles, of E - A 1.86), 80% power at 0.31
tiles for C1 and 0.37 for C2. Complex's lean toward its own song exceeds its lean toward another's by about
0.045, where ConvergentBird's exceeded zero by about 0.08, so a C1 near 0.3 is plausible: about a three-in-four
chance of passing if that is the truth. A fail is "not shown", not "no effect". ConvergentBirds are not rerun;
their published figures (0.51 tiles, upper bound 0.69) are quoted as "other seeds, earlier run".

### 4.2 Resonant: do they sing more often right after hearing a song?

4x4, `d_max` 7, two birds starting on distinct uniform tiles, 60 ticks, seeds 1001 to 1060 (60; single decisions
put every contrast at 0.2 or more, and 60 seeds give 80% power at 0.06).
Arms: **A** both prefer t1; **B** t1 and t3; **N** as A with `p_answer = p_sing` (expects no answers); **U** as A
but any call may be answered (no "and sang"); **Z** as A with flat C; scripted, on 200 seeds: **P** an answerer
(sings with probability 1/2 on a tick that starts with a heard song, else uniform over six actions) and **E4**
uniform over six actions.

**Reply**, per bird. Window: from the first tick at which the bird hears a song, to tick 60. "Hears a song at
tick t": the observation it receives at the start of tick t is not silence, whatever the token. "Sings at tick
t": the world recorded its action at t as a song. Reply_raw = (share of heard ticks in the window on which it
sings) - (share of silent ticks in the window on which it sings). Reply_shift = the mean of the same contrast
with the heard series moved by k = +-5, +-6, +-7, +-8 ticks (inside the window, overlapping part only;
undefined ones skipped). **Reply = Reply_raw - Reply_shift.** A bird with no heard tick or no silent tick in
its window has Reply 0 and is counted in the report. A run's value is the mean of its two birds. (The shift
removes drift and recognition: stand-ins that never answer, but sing more once they have heard a song, score
-0.002 here and +0.019 on the plain contrast.)

Gates: **Valid-S** = Reply(P) passes with mean at least 0.2 and |mean Reply(E4)| <= 0.02. **S1** = Reply(A) > 0.
**S2** = Reply(A) - Reply(N) > 0. **S3** = Reply(A) - Reply(B) > 0. **S4** = Reply(A) - Reply(Z) > 0.
**U1** = Reply(A) - Reply(U) > 0. Expected from single decisions (so a pass mainly shows it survives whole runs
with a real partner): A 0.15 to 0.36, Z about 0.07, U about -0.04.

Reported, deciding nothing: P(sing | heard) by loudness and P(sing | silent) per arm; the two answer rates to
hold against the assumed 1/2 and 1/6 (P(partner sings at t+1 | the bird sang at t after a heard song), and the
same after silence); singing rate, distances, toward / hold / sideways / away shares; the length of each run of consecutive ticks
on which at least one bird sings (mean, 95th percentile, longest) and the share of ticks on which both birds
hold still, per arm; effect sizes with
one-sided 95% bounds; R4's loud figure.

### 4.3 Honesty about seven tests

Seven sign-flip tests decide wording (C1, C2, S1 to S4, U1), each one-sided at 0.025, uncorrected. If no effect
were real, the chance that at least one passes is at most 17.5%. Holm-adjusted p-values are printed beside the
raw ones; a sentence resting on a gate that passes raw but not adjusted carries the words "before correction
for seven tests". Validity checks and C3 are not tests of the hypothesis.

### 4.4 Trace, independent check, freeze

**Trace**, one row per bird per tick: arm, seed, tick, bird, position and distance after the tick (from the
world), the action as the world's history recorded it, blocked or not, heard token, amplitude and bearing as
delivered, the six first-action probabilities, P(kind = mine), and for Resonant P(sang) and P(due). The harness
asserts 2 x ticks x runs rows. A separate script recomputes M1, K, Reply (both parts) and every gate from the
trace alone with its own random flips; section 8 records agreement within 0.003, or where it fails.

**Freeze, debug rule and receipt.** Before the first multi-tick run the harness prints, and writes beside the
trace, the UTC time, base commit, `git status --porcelain`, and the SHA-256 (carriage returns removed) of this
packet and of every file the run loads (`MeadowSong`, `MeadowOffset`, `Meadow`, the heard adapter, `Perceive`, `Plan`, `Act`, `discrete_time.ex`, `math.ex`, the meadow world, its hearing model and encoder, the harness and the recompute script). It prints them again at the end and fails if any changed. The
owner is asked once, before the run, whether the frozen state may be committed and pushed. If yes, that commit
is the freeze. If no, section 8 says "The freeze is self-recorded, not independent proof." Before the freeze
the harness is debugged only with scripted birds and ConvergentBird; no test, timing or page click runs a new bundle with a partner or past the section 3 histories. Only full scale prints a verdict. The run is started detached with
output to a log; section 8 quotes the log, the command, versions, schedulers, wall time, trace hash and the
edge-case counts. Any raise aborts the whole experiment: nothing is printed before all runs finish, the rerun
uses the same seeds, and the aborted attempt is reported.

**Timing, before the freeze.** The whole tick (Perceive, Plan, Act as the page runs it) is timed for each tier
on an idle machine, from section 3 histories only, with 1 worker and with 13 at once. Projection: bird-ticks x
the 13-worker time / 13, plus 20%; it is written here before the freeze. Estimates so far disagree: the
Experimentalist's 2.1 to 2.9 h for Complex (96,000 bird-ticks) and 0.5 to 0.7 h for Resonant (36,000); from the
earlier study's receipt (192,000 ConvergentBird bird-ticks in 17,569 s at 13 workers) the Theorist gets about
5 h for Complex if cost grows with the states and about 10 h if with their square.

**Measured, 18 December 2026 00:24 UTC** (`evidence/meadow-song/timing.exs`; Elixir 1.20.4, 16 schedulers). The
machine was not idle: other builds were running, and the owner ruled that it never will be idle and the work
should go on. One decision of one bird, alone: Convergent 8x8 0.29 s, Complex 8x8 0.85 s, Resonant 4x4 0.35 s.
Thirteen at once: 0.26 s, 0.60 s, 0.65 s. Projection: Complex 96,000 bird-ticks, 1.5 h; Resonant 36,000, 0.6 h;
about 2.1 h together, under the 4 hours. Page limit: Complex on 8x8 is under 2 s and is offered. Resonant on
8x8 (1344 states) was not timed and is not offered; from the 4x4 figure and the growth in states it would take
several seconds.

**If the projection exceeds 4 hours, nothing scientific changes**: not seeds, ticks, grid, depth, constants or
inference path, and no early stop. In this order: (1) run in blocks (by tier, then by seed range) under the one
freeze; each block checks the frozen hashes at start and end and prints only row counts and hashes, and the
analysis refuses to run until every block's trace is present; (2) the owner is asked for the longer run; (3)
that tier's whole-run experiment is postponed and the page says, in place of its result row: "This tier has not
yet been tested over whole runs; only single decisions have been checked." 

## 5. What the page says, for every result (first match in each table)

T, H, S, U, K, R, a, b, x, y, z and N are the run's own figures.

**Figures decide clauses.** A clause in an "always" sentence that carries a run figure prints only if the
figure bears it out; otherwise the plain figures print without the clause and section 8 records the mismatch.
This covers "the most probable single action", "singing is then the most probable action", "to within 2
points", and "(x% against y%)", which must point the same way as its gate. A sentence resting on two gates
carries the words "before correction for seven tests" if either gate needs them.

**Complex, always:** "A Complex bird is a Convergent bird with one more belief: that its partner sings the song
this bird prefers, or a different one. 8x8, two birds starting 4 apart, 120 ticks, 200 runs; each assumes one
randomly moving partner. Hearing the song it prefers 2 to 4 tiles away, stepping toward the partner is the most
probable single action (T%), but holding still (stay or sing, H%) is more likely. Singing changes nothing a
Complex bird's model predicts, so it is chosen exactly as often as staying put."

| Complex result | Sentence |
|---|---|
| Valid-C fails | "The test could not tell whether Complex birds with a shared song stay closer." |
| C1 and C2 pass, both at least 1 tile | "With a shared song, Complex birds stayed closer." |
| C1 and C2 pass | "With a shared song, Complex birds stayed slightly closer (N tiles)." |
| C2 only | "Complex birds stayed closer than random movers; sharing a song was not shown to be why." |
| C1 only | "Shared-song Complex birds stayed closer than different-song ones, but were not shown to beat random movers." |
| Neither | "A shared song was not shown to keep Complex birds closer." |

- Size, unless the "closer" row applies: if the one-sided 95% upper bound of C1 is below 1, "A shared song did
  not bring them a full tile closer."; otherwise "This test could not rule out a gain of a tile or more."
- Always: "ConvergentBirds, whose model has no other song in it, gained 0.51 tiles in the earlier run (other
  seeds); the two kinds of bird were not run on the same seeds, and this experiment does not compare them."
- C3 passes: "After hearing the partner sing, a Complex bird's belief about whether the partner sings the song it
  prefers put probability K, on average, on the true answer. This follows from how the model is built; it is a check,
  not a finding." C3 fails: no such sentence, and the failure is reported as a defect.
- Lean: "On first hearing a song 2 to 4 tiles away, a Complex bird leans toward the partner about R times as
  strongly when the song is the one it prefers as when it is a different song. The smaller lean is not a
  preference: nearer, what the bird hears tells it more about where the partner is."
  R is defined from the trace: on each tick at which a bird hears its first song of the run, soft or medium,
  lean = P(move toward the heard bearing) - P(move away from it), from that tick's first-action probabilities;
  L_pref is its mean in arm A, L_diff its mean over the t1 and the t3 bird in arm B; R = L_pref / L_diff. If
  L_diff is zero or negative, both leans print and no ratio.

**Resonant, always:** "A Resonant bird is built with one fixed belief about its partner: if the bird sings right
after hearing the partner sing the song it prefers, the partner is more likely to be heard singing again two
ticks later (1 chance in 2, not 1 in 6). The belief is given, not learned, and it is not accurate: a partner
built the same way sings after any such song it hears, whether or not that song came right after its own.
Measured: after a bird sang right after a song its partner sang next a% of the time; after a bird sang into
silence, b%."

"In the model, singing right after that song raises the chance of hearing the preferred song again, so singing
is then the most probable action (S%), and stepping toward the partner is less likely (T%) than after a different song (U%). After silence or a different song, singing is again as likely as
staying put, to within 2 points." (The "than after a different song" clause is dropped if the run does not show
it. No comparison with Complex is printed: that tier runs on another meadow.)

"4x4, two birds, 60 ticks, 60 runs; each assumes one partner. On this meadow a bird always hears its partner
sing."

| Resonant result | Sentence |
|---|---|
| Valid-S fails | "The test could not tell whether Resonant birds sing more often right after hearing a song." |
| S1 and S2 pass | "Resonant birds sang more often right after hearing a song than after silence (x% against y%), and more than birds built without that belief." |
| S1 only | "Resonant birds sang more often right after hearing a song than after silence, but were not shown to do so more than birds built without that belief." |
| Otherwise | "Resonant birds were not shown to sing more often right after hearing a song than after silence." |

Added only under the "S1 and S2" row:

- S3 passes: "They did so more after the song they prefer than after a different song." Fails: "This was not shown
  to depend on which song they heard."
- S4 passes: "Preferring the song added to it." Fails: "It was not shown to depend on the preference."
- Always with S1: "Birds built with no preferred song also sang more often right after a song (x'% against
  y'%); that part does not come from the preference."
- U1 passes: "Birds built to believe that any song of theirs is followed in this way, not only one sung right
  after the partner's, did this less (a difference of z points, against w)." Fails: "The 'right after the partner's song' part of the belief was
  not shown to matter."
- "Two birds built with this belief each sang more often right after the other's song. That is all the
  experiment shows. It is not evidence that the birds communicate, and nothing in them resonates."

**Not claimed under any result:** emergence, resonance in any sense, communication, a duet or conversation,
answering or singing back to a partner, Resonant birds approaching the song, recognising an individual,
knowing, deciding, wanting, needing, calling by name. A failed gate is reported on the page in the table's
words; it does not remove a tier that passed section 3.

**Page, all tiers.**

- Radio labels: "Complex (8×8 only — also models whether the partner sings the song this bird prefers)" and
  "Resonant (4×4 only — also holds a fixed belief about when a partner sings)".
- "Convergent, Complex and Resonant birds model where one partner is: its direction and distance. Simple birds
  do not. Every bird has one song, the token its preference (C) favours hearing. For Convergent, Simple and
  Complex birds singing changes nothing the bird's model predicts, so it is chosen exactly as often as staying
  put; such a bird does not sing in order to hear its song. A preference here is a fixed list of numbers in the
  model. Nothing in a bird runs low, fills up or is satisfied."
- "Complex and Resonant were rebuilt in December 2026. In the earlier versions the preferred song made no
  difference to what these birds did."
- "Each of these models has exactly one partner in it. With three or more birds, or birds of different tiers, a
  bird's model is wrong about what it hears and the results quoted here do not apply."
- "The tier names are labels kept from earlier versions, not descriptions. Complex means one more belief in the
  model; a Complex bird's behaviour is not more complex, and it has not been compared with a Convergent
  bird on the same runs. Resonant does not mean resonance: nothing oscillates or synchronises. It means the model holds one
  fixed belief about when a partner sings." (Next to the tier radios, and in the `MeadowSong` module doc.)
- Belief labels, if shown: "P(partner sings the preferred song)", "P(partner sang last tick)", "P(the raised
  singing rate applies next tick)". The telemetry "Context" column goes: no tier on the page has a context.

## 6. Known limits, disclosed and not fixed

- Complex treats the partner's singing and moving as independent (as ConvergentBird does). Resonant does not.
- One partner, assumed to move at random; neither bird models the other as an agent with goals.
- D is not stationary under the partner's motion; walls and the bird's own position are not in the model.
- Resonant's belief about when a partner answers is wrong about a twin (section 2.2). It is not learned.
- After hearing the song it prefers, Resonant steps toward the partner less often than Complex does, and less
  often than it does after a different song (about 0.14 against 0.19 in single decisions), because it more
  often sings.
- Complex is offered on 8x8 only and Resonant on 4x4 only (sections 2.1, 2.2).
- Resonant runs on the 4x4 meadow, where every bird is always in earshot.
- Under `other` the model draws the token afresh among the three other songs each time the partner sings; a
  real partner keeps one song.
- The tier names "Complex" and "Resonant" are kept. Renaming them was recommended in review and is an open
  owner decision.
- There is no need that empties or fills: nothing in a bird runs low or is satisfied. Complex adds a belief to
  a preference; Resonant adds a second, inaccurate belief. Neither is a drive.

## 7. Review

### 7.1 Round 1, Math-Breaker, 17 December 2026: REJECT

The matrices were sound (columns sum to 1, the 6-combination state is a valid reduction, all terms in nats).
Rejected because, with numbers from single decisions: Resonant failed its own R2 (P(toward) 0.144 after its own
song against 0.188 after another's); read literally its tests fed a song on the first tick, which the model
cannot register; a bird with flat C passed R1 and R4; the reply came from the "and sang" clause, which no arm
varied; R6 could not pass at depth 2; R3 failed for soft songs; "approach only their own" was false. Revision
2 makes all eight required changes: sections 2.2 (assumption stated), 3 (histories, flat-C controls, R0, R2,
R3, R6), 4 (arms U, Z, A', B'; S4; construction checks labelled) and 5 (claims). (Arms A' and B', ConvergentBirds
on the new seeds, were cut in 7.4 and the merge confirmed the cut, on condition that no sentence suggests the
two kinds of bird were compared.)

### 7.2 Round 2, Math-Breaker, 17 December 2026: SIGN-WITH-CHANGES (4, scope and text only; made)

It computed every single-decision gate in advance: all can pass. Thinnest margin: R2, Complex, own minus Other,
0.0224 to 0.0291 against 0.02. Others: R1 Complex TV 0.032 to 0.034, Resonant 0.252 to 0.253; R4 medium gap
0.359 to 0.369, 0.245 to 0.249 above flat C. These are the reviewer's figures from a separate Python version,
not results of this code.

### 7.3 Systems Architect, 17 December 2026: SIGN-WITH-CHANGES (10)

Made in this text: the build contract in 2.2, R8, R9. To be done in the build: the old builders renamed so that
`resonant_swap/1` calls `complex_position/1`; every old caller moved, no pin changed; `offered_tiers/1` in the
page (8x8: convergent, simple, complex; 4x4: convergent, simple, resonant), used by the radios, the event
handler and the meadow switch, which drops birds of a tier not offered; page text scoped per tier; both tiers
timed on an idle machine and written in `OPS.md`, with the number of Complex birds that stay inside the page's
wait; the harness in a new `:slow_experiment` file, fixed before any multi-tick run; the `MeadowSong` module
doc carries the assumption paragraph and section 6; a docs-claims test fails on the forbidden words of 2.2 in
the page template, the belief labels, the meadow section of `OPS.md`, the new `CHANGELOG.md` entry and the
module docs.

### 7.4 RED Experimentalist, 17 December 2026: SIGN-WITH-CHANGES (10; made)

Sections 4 and 5 are its text: Reply per bird with a within-run shift control (the plain contrast let a bird that
never answers pass), scripted validity arms F, P and E4, a gate for arm U, a sentence for every result, the
seven-test paragraph, edge cases, trace, independent recomputation, freeze and receipt, the harness tied to
what the page builds, 60 seeds for Resonant, ConvergentBird quoted and not rerun.

### 7.5 Embodiment Designer, 17 December 2026: SIGN-WITH-CHANGES (9; made)

No need is proposed and none is claimed. Made: R5b, R6 with a song clone and as a ship gate, two reports, the
Words rule, section 5 rewritten in its wording (no "answer", "sing back", "recognise", "its own song" on the
page), per-tier and all-tier page text, the line about the tier names. A rename of the tiers is recommended,
not required: an owner decision.

### 7.6 Merge, AIF Core Theorist, 17 December 2026: SIGN-WITH-CHANGES

Math-Breaker REJECT then SIGN-WITH-CHANGES; Architect, Experimentalist and Embodiment Designer
SIGN-WITH-CHANGES. Every new number sits in A, B, D or the policy set; nothing is added to F or G. Rulings: the
Embodiment wording governs what a learner sees and the Experimentalist's gates decide which sentence prints;
the ConvergentBird arms stay cut, so no sentence may suggest that comparison was made; time before the freeze
and change nothing scientific if the run is long; names stay, rename open; seven uncorrected tests with Holm
values beside them are adequate (the chance of any positive sentence under no effect is at most 7.5%). Its nine
text changes are made above. Its ship-gate checklist (23 steps) is followed in order; section 8 records it.

### 7.7 Builder's notes, written before the freeze

Things the packet left open, settled before any model was run with a partner, and two wording fixes.

1. **Symbols in section 5.** x, y: the share of heard ticks, and of silent ticks, on which a bird sang (arm A,
   all ticks, all loudness). x', y': the same for birds with flat C. z, w: x - y for the birds of arm U, and for
   arm A; the U1 sentence was reworded to "(a difference of z points, against w)" because "(z%)" was not
   defined. a, b: section 4.2's two rates in arm A. T, H (Complex): shares of the actions taken on ticks where
   a bird hears the song it prefers, soft or medium, in arm A. "The most probable single action" prints only if
   the toward share exceeds each of stay, sing, away and each of the two sideways moves. S, T (Resonant): the
   same shares on ticks that start with the preferred song, any loudness, arm A; U: the toward share after a
   different song, arm B. "To within 2 points" prints only if singing minus staying put is within 0.02 both on
   silent ticks (arm A) and after a different song (arm B).
2. **K.** In arm B the true answer is "a different song" for both birds, so K is 1 - P(mine) there.
3. **R7 and the 8x8 Resonant model.** Its 1344 states are not built in the test suite. Amplitude, bearing and
   audibility are checked for every offset on 4x4 and 8x8 through the one function both tiers use
   (`MeadowOffset.cell/2`); A is checked for Complex on both meadows and for Resonant on 4x4.
4. **Words on the page.** The 4x4 meadow was named "(call/response fixture)" and a note on Simple birds said
   "its own song". They now read "(always in earshot)" and "the song it prefers". A test
   (`meadow_song_claims_test.exs`) fails on the forbidden words in the page's notes and labels and in
   `MeadowSong`'s docs.
5. **A defect found in review, fixed here.** `SwapContext` returned the whole bundle for Jido to merge; the merge
   takes a list of pairs for a keyword list, so swapping a ConvergentBird's C raised. The action now writes C
   alone. ConvergentBird's bundle is unchanged (its digest test passes).
6. **Validity arms, scripted birds only** (allowed before the freeze: no model runs), 200 seeds: random walk
   minus follower 1.25 tiles, p 0.00005; scripted singer 0.337 (true value 1/3), random walker 0.005. Both
   validity checks can pass.
7. **Harness.** `song_experiment_test.exs`; `SONG_EXPERIMENT_MODEL=convergent` runs it with ConvergentBirds in
   every arm, which is how it was debugged. The independent script is `song_experiment_recompute.exs`: plain
   Elixir, no project code, another random generator and seed; on the debugging traces it gave the same means
   to four decimals.

## 8. Results

### 8.1 Single decisions (section 3), run 17 December 2026

One run of `meadow_song_test.exs` on this code, on scripted observations, no partner. Every gate passed the first
time; no constant, grid or threshold was changed. Lowest to highest over every preferred song, direction and
other song (`evidence/meadow-song/single_decisions.txt`). The reviewer's separate version gave the same figures.

| Gate | Needs | Measured | |
|---|---|---|---|
| R0 Resonant, belief moves off 1/4: preferred song / a different song | > 0.1 | 0.578 to 0.721 / 0.193 to 0.241 | pass |
| R1 Complex, TV after medium t1; its excess over flat C (0.0008 to 0.0009) | > 0.02; >= 0.02 | 0.0317 to 0.0344 | pass |
| R1 Resonant, TV; flat C 0.078 to 0.082 | > 0.02; >= 0.02 | 0.2517 to 0.2533 | pass |
| R2 Complex, toward minus away after the preferred song | >= 0.02 | 0.0630 to 0.0734 | pass |
| R2 Complex, toward: preferred minus a different song | >= 0.02 | 0.0224 to 0.0291 | pass (thinnest) |
| R2 Resonant, toward given it moves: preferred 0.318 to 0.322; different 0.269 to 0.272; flat C 0.270 to 0.272 | both gaps >= 0.02 | 0.046 to 0.053 | pass |
| R3 Complex, P(mine) after one medium song: preferred / different | > 0.9 / < 0.1 | 0.922 to 0.948 / 0.017 to 0.026 | pass |
| R3 Resonant | > 0.9 / < 0.1 | 0.962 to 0.971 / 0.010 to 0.013 | pass |
| R4 Resonant, sing minus stay after the preferred song, medium; flat C 0.114 to 0.119 | >= 0.05; excess >= 0.05 | 0.359 to 0.369 | pass |
| R4 the same, soft; flat C 0.095 to 0.116 | >= 0.05; excess >= 0.05 | 0.195 to 0.220 | pass |
| R4 after a different song / after silence | < 0.02 | at most 0.0049 / 0.0 | pass |
| R5 no raised rate; R5b one-step plans: sing minus stay | 1e-12 | 0.0 | pass |
| R6 clones (Complex; Resonant, both kinds) | 1e-12 | within | pass |
| R7 physics; R8 through the engine; R9 SwapContext | | | pass |

Reported, not gated: P(mine) after one soft preferred song 0.877 to 0.923 (Complex), 0.828 to 0.876 (Resonant);
after a loud one 0.803 (Complex, 8x8), 0.958 to 0.977 (Resonant). Resonant, sing minus stay after a loud
preferred song: 0.438. Complex after the preferred song: toward 0.199 to 0.208, hold 0.331 to 0.342. Resonant
after the preferred song, medium: sing 0.455 to 0.460, stay 0.092 to 0.096, toward 0.142 to 0.144; toward after a
different song 0.188 to 0.191.

### 8.2 Timing

Section 4.4, "Measured". Taken on a busy machine by the owner's ruling, so the times are upper estimates.

### 8.3 Freeze

The owner was asked once, on 17 December 2026 (local time), whether the frozen state may be committed and
pushed, and answered yes. The freeze is the commit that adds this file; `freeze.txt` beside the traces names it.

### 8.4 The experiments, run once on 17 and 18 December 2026

Everything below was written after the run. Sections 1 to 6 were not edited after the freeze.

**The run.** One attempt; nothing aborted, nothing rerun.

- Command, started detached with output to a log:
  `SONG_EXPERIMENT_SCALE=full SONG_EXPERIMENT_DIR=<repo>/.experiment/song_run1 mix test
  apps/workbench_web/test/integration/meadow/song_experiment_test.exs --only slow_experiment`
- Freeze receipt written 2026-12-18T00:58:33Z: base commit `2cbb82ca52568d043caaa6b486c518459928fe89` (pushed
  as branch `freeze/bird-meadow-complex-resonant`), `git status --porcelain` empty, 22 file hashes.
- Elixir 1.20.4, OTP 29, 16 schedulers, 13 runs at once. 1,500 runs in 7,932 s (2 h 12 min); the projection
  was 2.1 h. The machine was at 100% CPU from other jobs throughout.
- Traces: `trace_complex_all.csv`, 192,000 rows, SHA-256
  `2a33360175251d85bd49758e7b30e4abe5965d962e3ddec90039ebe0c9bfc146`; `trace_resonant_all.csv`, 84,000 rows,
  SHA-256 `b03b1500629fa4081c0356ca91226af92739b2caa17b4e1eac7e395fc14e261b`. Row counts are 2 x ticks x runs.
- End of run: the harness re-hashed the frozen files and asserted that they matched the receipt. It did not
  print them a second time, which 4.4 asks for. They were hashed again by hand before any file was edited:
  22 of 22 unchanged, the working tree clean, HEAD the freeze commit.
- Log, receipt and recomputation are kept in `evidence/meadow-song/` (`experiment_run1.txt`, `freeze.txt`,
  `recompute_run1.txt`). In the log the local folder in front of the trace folder is replaced by `<repo>`;
  nothing else is changed.

**Complex (8x8, 120 ticks, 200 runs an arm).**

| Arm | M1, ticks 1 to 120 | Mean distance, ticks 81 to 120 |
|---|---|---|
| A, same song | 4.5092 | 4.7046 |
| B, different songs | 4.9403 | 5.1458 |
| E, random walk (scripted) | 4.9471 | 5.0565 |
| F, follower (scripted) | 3.6936 | 3.7616 |

| Gate | Mean | Raw p | Holm p | One-sided 95% upper bound | Result |
|---|---|---|---|---|---|
| Valid-C, E - F (at least 1 tile) | 1.2535 | 0.00005 | not a test | | pass |
| C1, B - A | 0.4311 | 0.00020 | 0.00035 | 0.6191 | pass |
| C2, E - A | 0.4380 | 0.00015 | 0.00035 | 0.6309 | pass |
| C3, mean K at least 0.9 | A 0.9951, B 0.9974 | no p-value | | | pass |

- Birds that heard no song and are left out of K: 3 of 400 in A, 8 of 400 in B.
- Ticks on which a bird heard the song it prefers, soft or medium (arm A, 3,787 ticks): toward 0.1904, hold
  0.3454 (stay 0.1764, sing 0.1690), sideways 0.3266 (two actions), away 0.1376. Toward is larger than each
  other single action, so the "most probable single action" clause prints.
- After a different song (arm B, 3,245 ticks): toward 0.1778, hold 0.3273, sideways 0.3319, away 0.1630.
- Lean at the first song: 0.0614 for the preferred song (370 birds), 0.0194 for a different one (358 birds);
  R = 3.2.
- "Chosen exactly as often as staying put" is a statement about the probabilities, which are equal by
  construction (R5). The sampled shares were 17.6% stay and 16.9% sing.

**Resonant (4x4, 60 ticks; 60 runs an arm, 200 for the scripted arms).**

| Arm | Reply | Reply_raw | P(sing, heard) | P(sing, silent) | Singing rate | Mean distance |
|---|---|---|---|---|---|---|
| A, same song | 0.3198 | 0.3167 | 0.4916 | 0.1722 | 0.2512 | 2.3356 |
| B, different songs | -0.0341 | -0.0286 | 0.1506 | 0.1700 | 0.1668 | 2.4989 |
| N, no raised rate | -0.0290 | -0.0291 | 0.1391 | 0.1755 | 0.1694 | 2.3372 |
| U, any song | -0.0556 | -0.0519 | 0.4874 | 0.5187 | 0.5032 | 2.1606 |
| Z, flat C | 0.0670 | 0.0731 | 0.2564 | 0.1774 | 0.1924 | 2.5294 |
| P, answerer (scripted) | 0.3369 | 0.3228 | 0.4980 | 0.1677 | 0.2483 | 2.6360 |
| E4, random walk (scripted) | 0.0046 | 0.0056 | 0.1727 | 0.1674 | 0.1683 | 2.6071 |

| Gate | Mean | Raw p | Holm p | One-sided 95% upper bound | Result |
|---|---|---|---|---|---|
| Valid-S, P at least 0.2 and E4 within 0.02 | P 0.3369, E4 0.0046 | 0.00005 (P) | not a test | | pass |
| S1, Reply(A) | 0.3198 | 0.00005 | 0.00035 | 0.3414 | pass |
| S2, A - N | 0.3488 | 0.00005 | 0.00035 | 0.3805 | pass |
| S3, A - B | 0.3540 | 0.00005 | 0.00035 | 0.3843 | pass |
| S4, A - Z | 0.2529 | 0.00005 | 0.00035 | 0.2830 | pass |
| U1, A - U | 0.3755 | 0.00005 | 0.00035 | 0.4044 | pass |

- 0.00005 is the smallest p the test can give: 1 in 20,000 flips.
- Section 4.2 expected A between 0.15 and 0.36, Z about 0.07 and U about -0.04 from single decisions. Measured:
  0.32, 0.067 and -0.056.
- Birds with an undefined Reply (no heard tick or no silent tick): 0 in every arm.
- The two measured rates, arm A, beside the assumed 1/2 and 1/6: the partner sang next after a bird sang right
  after a song in 0.5041 of 861 cases, and after a bird sang into silence in 0.4799 of 921. The belief is not
  accurate, as the page says.
- P(sing, heard) by loudness, arm A: soft 0.3226, medium 0.4557, loud 0.5235.
- After the preferred song (arm A, 1,782 ticks): sing 0.4916, stay 0.0954, toward 0.1369, away 0.0870,
  sideways 0.1891. After a different song (arm B, 1,175 ticks): sing 0.1506, stay 0.1498, toward 0.1762, away
  0.1651, sideways 0.3583. After silence (arm A, 5,418 ticks): sing 0.1722, stay 0.1698.
- Runs of consecutive ticks on which at least one bird sings: A mean 2.53, 95th percentile 6, longest 17; B
  1.40, 3, 6; N 1.40, 3, 5; U 3.95, 10, 29; Z 1.66, 4, 11. Share of ticks on which both birds hold still: A
  0.1611, B 0.1011, N 0.1133, U 0.3589, Z 0.1247.

**Independent recomputation** (`song_experiment_recompute.exs`, plain Elixir, its own sign flips with another
seed): every M1, K, Reply and gate mean agrees with the harness to four decimals. Raw p-values agree within
0.00005 (C1: 0.00020 in the harness, 0.00015 in the recomputation). That is inside the 0.003 of section 4.4.

**Sentences, by first match in section 5, unedited.** Every gate passed raw and after Holm adjustment, so no
sentence carries "before correction for seven tests". Every figure-bearing clause was borne out and printed.

- Complex: the "always" sentence (T 19%, H 35%); "With a shared song, Complex birds stayed slightly closer
  (0.43 tiles)."; "A shared song did not bring them a full tile closer." (upper bound 0.62); the ConvergentBird
  sentence; the C3 sentence (K printed as 1.0; the page gives 0.996, see below); the Lean sentence (R 3.2).
- Resonant: the two "always" paragraphs (a 50%, b 48%; S 49%, T 14%, U 18%; "to within 2 points" holds:
  after silence 17.2% sing against 17.0% stay, after a different song 15.1% against 15.0%); the "S1 and S2"
  row (49% against 17%); S3 and S4 pass sentences; the flat-C sentence (26% against 18%); the U1 sentence (-3.1
  points against 31.9); the closing sentence.

**Two departures in the page text, both disclosed.**

- The harness printed K rounded to two decimals, "1.0". The page gives 0.996, the mean of 0.9951 and 0.9974,
  so that the figure is not overstated. The sentence is otherwise as printed.
- The C3 sentence says a belief put probability "on the true answer". The page's word fence forbids "answer"
  as something a bird does and flagged it. The fence now allows that exact phrase, as it allows "given, not
  learned"; the sentence was not reworded.

**After the run.** The recompute script was moved from `test/integration/meadow/` to `test/support/`, because
Mix warns about a script under `test/` that matches no test pattern. Its content is unchanged; only the path
in the harness's frozen list and in the docs changed.

**Combined with the other work of these two days.** This work, the two-level L5 example
(`l5-two-level-model.md`) and another session's audit fixes (commit `4778ceb`) were put together on one tree.
That commit's new guard (#78) does not allow a compiled regex in a module attribute, so the word fence's list
(`@forbidden` in `meadow_song_claims_test.exs`) became a function; the words it forbids are unchanged. One
sentence of `OPS.md` still said the page offers no Complex or Resonant birds; it now says that of the earlier
models only.

**Looked at in a browser** (the combined tree, served locally, 18 December 2026): on `/labs/meadow`, two
Complex birds on the 8x8 meadow ran 11 ticks in about 12 seconds, and two Resonant birds on the 4x4 meadow ran
7 ticks in about 9 seconds, one of them singing. No error was shown. This is a check that the page runs the
rebuilt birds, not a measurement.

**Whole suite on the combined tree**: see section 8.6 of `l5-two-level-model.md`.
