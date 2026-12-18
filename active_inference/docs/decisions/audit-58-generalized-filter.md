# Audit leftover #58: generalized filter velocity precision. Registered gates (written before any after-run)

Registered 2026-12-17T18:18:51Z, on base `f66d07e`, before the change was implemented. Review record: lab-team review of
17 December 2026 (Math-Breaker, Systems Architect, RED Experimentalist, Embodiment Designer, AIF Core Theorist
merge), merged verdict SIGN-WITH-CHANGES. Results are recorded at the end of this file, next to their gates, with
the commit and the log lines. Reviewers are AI agents; no person has reviewed this.

Code: `apps/agent_plane/lib/agent_plane/skills/generalized_filter.ex`,
`apps/agent_plane/lib/agent_plane/actions/continuous_step.ex`. Evidence: `audit-rest-evidence/58/`.

## Fault (measured on HEAD, `58/before_p58_59.log`, `58/before_T58c_baseline.log`)

HEAD's velocity update is `v <- v - h*kappa*pi_f*((v - f) + (v - dy))`: the order-1 *sensory* error (dy - v) is
weighted by the *dynamics* precision pi_f. Consequences:
1. Fixed point v* = (f + dy)/2: with f = 0 the velocity settles at half the measured rate whatever pi_f is
   (constant dy = 2 gives v = 0.9999999999999989 at every pi_f).
2. The sub-step rule n = ceil(dt*kappa*max(pi_s, pi_f)) bounds h*kappa*pi_f <= 1 but the velocity's gain is
   2*h*kappa*pi_f, so the amplification 1 - 2*h*kappa*pi_f reaches -1: at pi_f = 40, 120, 200 (dt .05, kappa .5)
   v alternates 1, 0, 1, 0 forever.

## Typed model spec

```
State        x (order 0, position belief), x' = v (order 1, velocity belief). Both are beliefs about the
             signal, not the signal.
Obs          y (order 0); y' = dy (order 1): supplied by the caller, or the one-step difference
             (y_k - y_{k-1})/dt formed by trajectory/2 and ContinuousStep. Absent on the first step.
Model        p(y, y', x, x') = N(y; x, 1/pi_s) N(y'; x', 1/pi_s1) N(x'; f, 1/pi_f), f = f_prior constant
             (0 = a free particle). Truncated at order 1: no x'' term, no f'(x) coupling.
F            1/2 [pi_s (y - x)^2 + pi_s1 (y' - x')^2 + pi_f (x' - f)^2]; with no y' the middle term is absent.
Update       explicit Euler on -dF, n equal sub-steps, h = dt/n:
               x <- x + h (v - kappa pi_s (x - y))                         (unchanged)
               v <- v - h kappa [pi_f (v - f) + pi_s1 (v - dy)]             (with dy)
               v <- v - h kappa pi_f (v - f + 0.0)                          (no dy: HEAD's expression, kept as is)
Fixed point  constant dy: v* = (pi_s1 dy + pi_f f)/(pi_s1 + pi_f)
Precisions   pi_s   precision of y (sensor), default 10.0
             pi_s1  precision of y' = [pi_s] * time^2; {:or, [:float, nil]}, default nil (resolved below)
             pi_f   precision of the prior that x' stays at f, default 1.0
             kappa  gradient-step gain (one gain for both orders, as on HEAD), default 0.5
No           action, preference, policy, learning.
Sub-steps    n = ceil(dt kappa max(pi_s, pi_f + pi_s1)) with dy; max(pi_s, pi_f) without (HEAD's rule), so each
             diagonal entry of the Euler Jacobian, 1 - h kappa pi_s and 1 - h kappa (pi_f + pi_s1), is in [0, 1)
             for positive precisions: monotone relaxation, no sign flip.
             substeps/5 :: {:ok, pos_integer} | {:error, Jido.Error.t()}; above @max_substeps = 10_000 it returns
             Jido.Error.validation_error(..., kind: :config). run/2, trajectory/2 and ContinuousStep return it.
Interfaces   resolve_pi_s1(pi_s, dt, dy_source, explicit \\ nil), dy_source :: :none | :difference | :supplied,
             one pure function used by run/2, trajectory/2 and ContinuousStep.
             trajectory/2 :: [point] | {:error, Jido.Error.t()}. ContinuousStep uses `with`.
```

### The default pi_s1 and its derivation

An explicit `pi_s1` always wins. Otherwise `pi_s1 = pi_s * dt^2 / 2` (0.0125 at pi_s 10, dt 0.05).

In generalized filtering the precision of the generalized sensory noise is S(gamma)^-1 (x) Pi_z (Friston 2008,
"Hierarchical models in the brain"; Friston, Trujillo-Barreto & Daunizeau 2008, "DEM: a variational treatment of
dynamic systems"). For a Gaussian autocorrelation of width s the order-1 entry is pi_s1 = 2 s^2 pi_s: the rougher
the noise (small s), the smaller the precision of the higher orders (Buckley, Kim, McGregor & Seth 2017, "The free
energy principle for action and perception: a mathematical review"). Here y' is not a separate sensor: it is the
one-step difference of two samples whose noise is independent, so Var((z_k - z_{k-1})/dt) = 2 sigma^2/dt^2 and
pi_s1 = dt^2/(2 sigma^2) = pi_s dt^2/2, the same as s = dt/2. A caller who supplies `dy` without `pi_s1` gets
the same default; it is documented as assuming `dy` is such a one-step difference.

Option "assume smooth noise": `pi_s1 = pi_s` (the packet's original default). It ships only as a named recipe
option; T58e reports both.

### ClaimFence

One hidden state, two orders, explicit Euler, constant f. The default assumes independent noise per sample. v is a
belief: at the default 0.0125 and f = 0 a constant measured rate dy gives v* = 0.0123 dy (pi_s1/(pi_s1 + pi_f) at
pi_f 1), so v stays small and x tracks mainly through its sensor term. Every number the continuous recipes show
changes.

## Paired RED gates (HEAD is the control; every gate passes pi_s1 explicitly)

Definitions. *late max|v|*: max |v_k| over the last 300 of 600 `trajectory/2` points. *lag*: argmax over
L in 0..41 (one period of sin 3t is 41.9 steps) of sum_k v_k * ydot(t_k - L dt) over the last 300 points, ydot the
true derivative 3 cos 3t. Constant-dy runs: `run/2` repeated from v = 0 with y = x = 0, f = 0, pi_s 10, kappa 0.5,
dt 0.05. HEAD numbers: `58/before_T58c_baseline.log` (probe `probes/58/gates_measure.exs`; its in-probe copy of
HEAD's integrator equals the compiled HEAD module bit for bit).

| Gate | Input | PASS | HEAD |
|---|---|---|---|
| T58a | constant dy = 2, pi_f 1, 5000 steps, pi_s1 = 0.0125 / 1 / 10 | v within 1e-6 of 0.024691 / 1.0 / 1.818182 | 0.9999999999999989 at all three |
| T58b | constant dy = 1, pi_f 1..200, pi_s1 = 0.0125 and 10, 2000 steps | (i) 0 <= 1 - h kappa (pi_f + pi_s1) < 1 with h = dt/n from substeps/5; (ii) over the last 101 values, successive differences with \|dv\| > 1e-12 never change sign | pi_f 40, 120, 200 flip (99 sign changes each), at both pi_s1 (ignored) |
| T58c | y = sin 3t, 600 steps, pi_s 10, pi_f 1, pi_s1 10 | late max\|v\| = 2.47 +- 0.02 (this Euler scheme's steady-state gain gives 2.471) | 0.4853404149509235 at HEAD's defaults (re-measured; the packet's "~1.5" was at pi_f 10-39) |
| T58d | y = sin 3t, 600 steps, pi_s 10, pi_s1 = 10 and 0.0125, pi_f 0.5 -> 5 | amplitude (late max\|v\|) falls; lag does not rise | amplitude 0.2496 -> 1.3301 (rises), lag 9 -> 3 |
| Ablation | 2,000 random inputs | the new integrator with pi_s1 := pi_f and HEAD's sub-step count equals an in-test copy of HEAD's update within 1e-12 (x and v) | (new function) |
| Identity | dy = nil, 2,000 random inputs, seed {58,1,1} | run/2's x, v and f bit-identical (===) to an in-test copy of HEAD | holds by construction (guard) |
| Cap | parameters needing more than 10,000 sub-steps | run/2 returns {:error, %Jido.Error.ValidationError{}}; trajectory/2 and ContinuousStep return it | no cap: returns {:ok, _} after n sub-steps |

Random inputs (ablation, identity): y, x, v, dy, f uniform in [-5, 5]; pi_s, pi_f uniform in [0.01, 200];
kappa in [0.01, 2]; dt in [0.001, 0.5].

FALSIFIES: v* off by more than 1e-6; any multiplier outside [0, 1); any sign flip counted as above; T58c outside
2.47 +- 0.02; T58d amplitude not falling or lag rising; ablation difference > 1e-12; any dy = nil bit difference;
a cap overrun that does not return the error.

### T58e (reported, not gated)

y_k = sin(t_k) + sd N(0,1), sd 0.3 and 0.1, dt 0.05, 400 steps, seeds 1..20 (`:rand.seed(:exsss, {58, seed, 5})`,
the same noise for every arm), pi_f 1, kappa 0.5, pi_s 10 (library default) and 20 (sinusoid-tracker recipe).
Median over seeds of rms(v - cos t) and rms(x - sin t) over steps 200..399, for three arms: derived default
(pi_s1 = pi_s dt^2/2), smooth-noise option (pi_s1 = pi_s), HEAD. Not a gate: the hidden cos t is not something the
model is told, and v's error there mostly measures the f = 0 prior.

## Results (recorded 2026-12-17, after the run)

Code state: working tree on `f66d07e`, uncommitted (generalized_filter.ex, continuous_step.ex, the three
continuous recipes, new test `apps/agent_plane/test/regressions/issue_58_velocity_precision_test.exs`). Logs are in
`audit-rest-evidence/58/`.

New tests on HEAD's code (`before_tests.log`, the two lib files put back to HEAD): **1/9 passed** (the identity
guard); T58a, T58b(ii), T58c, T58d fail on their numbers, T58b(i), ablation, resolve and cap fail on the missing
functions or on HEAD returning `{:ok, _}` after 25,000 sub-steps. After the change (`after_tests.log`): new tests
9/9, together with the existing GF tests 29/29.

| Gate | Result after | Log line | Verdict |
|---|---|---|---|
| T58a | v = 0.024691358024691294 / 0.9999999999999989 / 1.818181818181818 | `after_gates_measure.log` "== T58a" | PASS |
| T58b | (i) every multiplier in [0, 1); (ii) 0 pi_f values with sign changes at pi_s1 0.0125 and 10 (HEAD: 40, 120, 200) | `after_gates_measure.log` "== T58b"; `after_tests.log` | PASS |
| T58c | late max\|v\| = 2.471602164680317 (HEAD at its defaults 0.4853404149509235) | `after_gates_measure.log` "== T58c" | PASS |
| T58d | pi_s1 10: amplitude 2.563 -> 1.9053, lag 3 -> 2; pi_s1 0.0125: 0.0063 -> 0.005, lag 10 -> 6 | `after_gates_measure.log` "== T58d" | PASS |
| Ablation | max \|new - HEAD\| = 8.35e-14 over x and v (bit-equal in 771/2000; HEAD sub-step counts up to 176) | `after_ablation_identity.log` | PASS |
| Identity | x, v, f, err_sensor, err_dynamics bit-identical in 2000/2000 (+3 signed-zero cases in the test) | `after_ablation_identity.log`; `after_tests.log` | PASS |
| Cap | run/2, trajectory/2, ContinuousStep return `{:error, %Jido.Error.ValidationError{kind: :config}}`; 10,000 allowed, 10,001 refused | `after_tests.log`; HEAD in `before_tests.log` | PASS |

At the derived default the velocity estimate is small: late max|v| on sin 3t is 0.0062 (pi_s 10, pi_f 1), against
0.485 on HEAD (`after_p58_59.log`, `after_gates_measure.log`). That is the fixed point the default implies
(pi_s1/(pi_s1 + pi_f) = 0.0123), not a fault of the update.

### T58e (reported, not gated), `58/T58e_report.log`

Medians over 20 seeds of rms(v - cos t) / rms(x - sin t), steps 200..399:

| pi_s | noise sd | derived default | smooth-noise (pi_s1 = pi_s) | HEAD |
|---|---|---|---|---|
| 10 | 0.3 | 0.7030 / 0.1479 | 1.5912 / 0.1787 | 0.5611 / 0.1372 |
| 10 | 0.1 | 0.7031 / 0.1088 | 0.5432 / 0.0666 | 0.5456 / 0.0842 |
| 20 | 0.3 | 0.7010 / 0.1755 | 3.4216 / 0.2805 | 0.5611 / 0.1770 |
| 20 | 0.1 | 0.7011 / 0.0657 | 1.1420 / 0.1007 | 0.5456 / 0.0620 |

The derived default's rms(v - cos t) is higher than HEAD's in all four conditions (its v stays near 0, and
rms(cos t) = 0.707); its rms(x - sin t) is higher than HEAD's at pi_s 10 and within 0.004 of it at pi_s 20. The
smooth-noise option is best at pi_s 10, sd 0.1 and worst everywhere else.

### Recipe claims at the derived default, `58/after_recipe_claims.log`

Tradeoff grid (noise sd 0.1, 300 steps, 20 seeds): rms(x - y) falls as pi_s rises (0.62 -> 0.24 -> 0.066 ->
0.001) and MSE(x - sin t) rises from 0.0046 at pi_s 20 to 0.0097 at pi_s 100 (x copies the noise); rms(v) falls as
pi_f rises in every row; rms(x) falls as pi_f rises in every row but by at most 0.0008; v's lag falls (28 -> 23 ->
7 steps); x's lag does not change with pi_f. With the smooth-noise option rms(x) falls 0.566 -> 0.371 (pi_s 1) and
0.785 -> 0.714 (pi_s 5) as pi_f goes 0.5 -> 5, and x's lag rises at pi_s 5 (2 -> 4 steps) and pi_s 20 (0 -> 1).
Sinusoid tracker (pi_s 20, pi_f 1, 400 steps): mean|x - sin t| 0.0543, rms(x - sin t) 0.0670 against the
readings' 0.1010 (smoothing holds). `mix cookbook.validate`: 51 recipes, 0 errors (`after_cookbook_validate.log`).

## After the second re-check (18 December 2026): is there a better default for `pi_s1`?

An independent re-check of #58 found the fix holds and the stated limit is true: at the default rate
precision `pi_s1` (0.0125 at `pi_s` 10, 0.025 at `pi_s` 20) the velocity estimate on the sinusoid fixture
stays near 0 (largest late |v| 0.0062 against an amplitude of 3). We measured whether another default would
track velocity without making position tracking or stability worse. It does not exist, so the default is
unchanged.

Fixtures: `pi_f` 1, kappa 0.5, dt 0.05; noisy fixtures are the median of 20 seeds. Each cell is
rms(v − true velocity) / rms(x − true position). The first data column is the current default.

| pi_s, fixture | default | 0.5 | 1 | 2 | 5 | 10 | 20 | 100 |
|---|---|---|---|---|---|---|---|---|
| 10, sin 3t, clean | 2.10 / .281 | 2.07 / .277 | 2.02 / .271 | 1.89 / .257 | 1.46 / .209 | 0.92 / .154 | 0.45 / .114 | 0.16 / .058 |
| 10, sin t, noise 0.1 | .703 / .109 | .623 / .096 | .546 / .084 | .429 / .068 | .345 / .059 | .543 / .067 | 1.14 / .085 | 2.74 / .093 |
| 10, sin t, noise 0.3 | .703 / .148 | .626 / .141 | .561 / .137 | .516 / .134 | .800 / .148 | 1.59 / .179 | 3.42 / .240 | 8.21 / .268 |
| 20, sin t, noise 0.1 | .701 / .0657 | .623 / .0630 | .546 / .0620 | .429 / .0630 | .345 / .0705 | .543 / .081 | 1.14 / .101 | 2.74 / .105 |
| 20, sin t, noise 0.3 | .701 / .1755 | .626 / .1755 | .561 / .1770 | .516 / .1819 | .800 / .197 | 1.59 / .226 | 3.42 / .281 | 8.21 / .307 |

- Tracking velocity well needs `pi_s1` of about 10 or more. On noisy signals that makes the velocity error
  worse than an estimate of 0 (0.70), and at `pi_s` 20 it makes the position error worse too.
- Every value that never worsens position (up to 0.5) leaves the velocity error at 0.62 or more, about 0.88
  of the zero-estimate baseline: the estimate is at most a third of the true rate.
- The recipes show the same: on the precision trade-off grid, `pi_s1` 2 raises the error at `pi_s` 100
  (0.0102 against 0.0100); the bridge recipe at dt 0.5 tracks x worse (0.133 against 0.118).
- Every value is stable by construction; the only enforced limit is the 10,000 sub-step cap (at dt 0.05 and
  kappa 0.5, `pi_s1` up to 399,999 is accepted and 400,000 refused).

The limit to state: in this truncated model (position and one derivative), a velocity estimate with both low
lag and low noise is not reachable by choosing `pi_s1`. The CHANGELOG entry for #58 says so. The registered
gates above still use the words "free particle"; since 18 December the code and recipes describe f = 0 as a
prior that the particle comes to rest (#28), which is what it does.
