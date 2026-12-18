# Audit leftovers #50 and #146: registered gates (written before any after-run)

Registered 2026-12-17T18:16Z, before the change was implemented. Review record: lab-team review of
17 December 2026 (Math-Breaker, Systems Architect, RED Experimentalist, Embodiment Designer, AIF Core Theorist
merge), merged verdict SIGN-WITH-CHANGES for both items. Results are recorded at the end of this file, next to
their gates, with the commit and the log lines. Reviewers are AI agents; no person has reviewed this.

## #50 Probability floor

### Typed model spec
- A, B, C, D unchanged. Messages (ln A^T o, ln s, the mean-field (ln B)s) stay floored at 1e-16
  (`Math.log_eps/1`, the SPM `spm_log` convention; issue #28 §7 and the UNI ruling rely on it).
- Two named functionals:
  - **F** (the objective, unchanged): eq. 4.11 with floored logs. It scores policies, enters q(pi).
  - **F_exact** (report-only): the same terms with `Math.log_exact/1`:
    `F_exact[q] = sum_tau q_tau . (ln q_tau - ln A^T o_tau - ln prior_tau) = KL[q || p(s|o)] - ln p(o) >= -ln p(o)`
    for every q, including the engine's own posterior. It never enters q(pi), G or any decision.
- `Math.log_exact :: vec -> vec`: `ln(max(x, 5.0e-324))`, exact for every positive double; an exact zero maps to
  ln(5e-324) = -744.44, the finite stand-in for -inf (BEAM floats have no infinity). Same negative-entry guard as
  `log_eps`.
- Habit prior: `log_habit/1` = exact ln E (E = 0 policies stay excluded), shared by `policy_posterior/4` and
  `SophisticatedPlan`'s beam scoring.
- KL action (`AgentPlane.Skills.KLDivergence`) result `kl :: float | :infinity` via `Math.kl_checked/2`;
  `compute/2` (used inside EFE) stays floored and says so.
- ClaimFence: the bound is guaranteed for F_exact only. On the mean-field path, where B has exact zeros, F_exact
  uses the -744.44 stand-in in the (ln B)s term; the bound F >= -ln p(o) - T*n*1e-16 is what is claimed for F
  there. Beliefs are unchanged: such a model can still get a wrong posterior (0.5/0.5 where the exact posterior
  is 1/0).

### Pre-run census (T50e), `audit-rest-evidence/50/census_before_registration.log`
54 shipped bundles (every runnable recipe compiled as its Run button does, the 3x3 maze, the four Meadow tiers
at 4x4, Birdsong, the cue task): **0 have entries in (0, 1e-16)**; 53 have exact zeros in A, B or D; **1 is
clean (Birdsong)**. So the exact-ln-E arm changes no shipped behaviour, and the |f_exact - f| tolerance gate
applies to Birdsong only.

### Paired RED gates (HEAD is the control)
- Arm (i) f_exact:
  - T50a/T50f: on D = [1e-300, 1], A = B = I, o = 0: `f_exact >= 690.7755 - 1e-9` through `choose_action`, on both
    inference paths (HEAD reports f = 36.148 exact path, 36.841 mean-field).
  - T50b: 300 random models (seed {50,1,1}, entries down to 1e-40, gamma 1, precision_vector nil), engine's own
    posterior: `f_exact >= -ln p(o) - T*n*1e-16`; the gap KL[q_engine || q_exact] is logged, not gated.
  - Identity: policy posterior, action, chains and f bit-identical to HEAD on every census bundle (f_exact is
    report-only), 3 ticks, fixed rng; and q(pi) bit-identical whether or not f_exact is computed.
  - T50e: on clean bundles, `|f_exact - f| <= n*(T+1)*1e-16*707.6`.
- Arm (ii) exact ln E: `policy_posterior(F=[0,0], G=[-20,0], E=[1e-30,1], T=1)`: pi_0 = 4.8517e-22 within 1e-6
  relative (HEAD 4.85e-8); bit-identical to HEAD when E is nil or min E >= 1e-16.
- Arm (iii) KL action: disjoint support returns `:infinity` and survives `Jason.encode!/1`; overlapping support
  equals `Math.kl/2` within 1e-12.
- FALSIFIES: any q(pi)/action/chain/f difference in arm (i); f_exact below the bound on either path; the stand-in
  used without saying so.

## #146 Perceive vs Plan on the mean-field path

### Typed spec (inference schedule only; F, G, model unchanged)
- `DiscreteTime.inference_max_iters/0`: 4 -> **64** (library cap; Perceive's default `n_iters` follows it). The
  canvas `perceive.n_iters` default stays 8 (disclosed: Labs runs specs with cap 8).
- Stop rule unchanged: a pass whose largest belief change is <= 1e-6. That bounds the last step, not the distance
  to the fixed point.
- `sweep_state_beliefs_with_stats/8 -> {beliefs, %{passes, converged?, max_delta}}`; `/8` delegates and is unchanged.
- Perceive writes `inference_stamp :: %{t, passes, converged?, fingerprint} | nil` (mean-field path only; nil on
  the default exact path, which is left exactly as it was).
- Fingerprint: `:erlang.phash2` of what the sweep reads: A and B after precision, the learned log-likelihood,
  the prior, policies, horizon, precision_vector, inference_path, and the latest observation. NOT C (a context
  swap of C between Perceive and Plan does not change the chains).
- `choose_action/5`, `opts[:warm] :: :resweep | {:scored_as_is, stamp}`; `/4` = `:resweep`. Plan and
  SophisticatedPlan (only when it reuses the bundle's own policies) pass the stamp only when t, prior_for_t,
  converged? and the fingerprint all match; the span records which path ran.
- ClaimFence: on these models 64 passes miss the fixed point in about 1% (5/400); such a sweep is flagged
  "stopped at the pass limit; not converged", never presented as the agent being unsure. Gauss-Seidel coordinate
  ascent cannot 2-cycle; the issue is slow convergence.

### Paired RED gates (HEAD is the control)
- Single variable: cap 4 -> 64, and a continuation of 0 passes when the stamp matches.
- Inputs: 400 random mean-field models (3 states, 3 obs, horizon 2, sharpness 1 and 2, seed {146,2,3}); the 3x3
  maze on both paths; a 20-tick mean-field maze episode with fixed rng.
- PASS (all): every chain flagged converged is within 1e-5 of a 3,000-pass tol-0 reference started from Perceive's
  output; exactly the cap-hit models carry `converged?: false, passes: 64`; passes-to-tolerance histogram logged;
  stamp negative controls (prior_for_t != t, changed A or B, not converged -> re-sweep; a change to C only -> skip);
  each episode tick: Plan's chains equal Perceive's bit for bit when the stamp matches (a construction check);
  exact path: posterior, action, f and g bit-identical to HEAD, and `choose_action/4` without a stamp too; cost
  gated on pass counts.
- FALSIFIES: a converged chain more than 1e-5 from the reference; a cap hit without the flag; a skip on a
  mismatched stamp; any bit difference on the exact path.

## Results (filled in after the runs)

Runs on 2026-12-17, working tree on `f66d07e` (not yet committed). Logs are in the audit evidence folder
(`audit-rest-evidence/50/` and `/146/`); "master" is an untouched clone of `f66d07e`.

### #50
- New gates on master's code: `issue_50_146_exact_scores_and_cap_test.exs` 0/9 pass; the agent-plane gates
  together with the updated `issue_147_sweep_convergence_test.exs` 5/12 (`50/before_tests.log`).
  After: 21 passed and 16 passed (`50/after_tests.log`; the second run also covers `issue_50_test` and
  `issue_142`).
- T50a/T50f: `f_exact` >= 690.7755 on D = [1e-300, 1] on both paths (in the test file). The objective `f` is
  still 36.84 there, by design (`50/after_p50.log`: VFE and the KL skill's `compute/2` return 36.841).
- Habit: E = [1e-30, 1] with G = [-1000, 0] now gives q(pi) = [4.8517e-22, 1.0], the analytic value; master
  gave the floored result (`50/before_p50.log` vs `after_p50.log`).
- KL action: `kl([1,0],[0,1])` returns `:infinity` (master: 36.84).
- Identity: 21 hash lines (policy posterior, action, chains, f on every census bundle, 3 ticks, fixed rng) are
  the same on master and after; the only differing line is the cap printout 4 -> 64 (`50/before_identity.log`,
  `50/after_identity.log`).

### #146
- 400 mean-field models (`146/before_p146_gates.log` vs `146/after_p146_gates.log`):
  - master (cap 4): Perceive vs Plan chains differ in 400/400, > 1e-5 in 387, max 0.416; Plan's chains are
    > 1e-5 from the 3,000-pass reference in 319.
  - after (cap 64): 395 converged, all within 6.1e-6 of the reference (gate 1e-5); 5 stopped at the pass limit,
    each with `converged?: false, passes: 64` (max distance 5.2e-4). Perceive vs Plan differ in those 5 only,
    because an unconverged sweep is re-swept by design.
  - passes-to-tolerance histogram: every model needs more than 4 passes, 353 need more than 8; median 14,
    90th percentile 30; 5 models at the cap.
- 3x3 maze: exact path diff 0.0 on both builds; mean-field 0.0025 -> 0.0.
- 20-tick mean-field maze episode (`146/before_episode.log`, `146/after_episode.log`): master's per-tick diff
  is > 0 on all 20 ticks, max 6.2e-4; after, 0.0 on all 20 ticks, every stamp `converged? true`.
- Stamp negative controls (prior_for_t != t, changed A or B, not converged -> re-sweep; C only -> skip) and the
  exact-path bit identity are in `issue_50_146_agent_gates_test.exs` (passing).
- Disclosed residual: with the canvas default `perceive.n_iters` 8, 353/400 random models still differ
  (`146/after_p146_gates_canvas_cap8.log`), all flagged `converged?: false`. SpecCompiler and the Labs pages
  never set the mean-field path, so cap 8 only runs on the exact path there; a code caller who builds a
  mean-field agent with `n_iters: 8` gets the flag, not a silent difference.
