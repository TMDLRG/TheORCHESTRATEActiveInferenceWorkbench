defmodule AgentPlane.Skills.ExpectedFreeEnergy do
  @moduledoc """
  EFE decomposition (eq 2.6 / 4.9 / 4.10) for one belief slice, with `C` the
  `preference_c` input.

  `preference_c` is a **probability distribution** over observations
  (non-negative entries that sum to 1), not the log-preference vector the rest
  of the project calls `c` (`bundle.c`, the `c_log` argument of
  `ActiveInferenceCore.DiscreteTime.expected_free_energy/5`). Convert a log
  vector with `ActiveInferenceCore.Math.softmax(c_log)` (exponentiate, then
  normalise); go back with `Enum.map(preference_c, &:math.log/1)`. A log C
  (negative entries) or an unnormalised C is not a distribution, and `run/2`
  raises `ArgumentError` for it (`KLDivergence.compute/2`, issue #142) rather than
  return a meaningless risk (issue #11).

  The decomposition:

      G(π) = E_q(s)[ H[P(o|s)] ] + KL[ q(o) ‖ C ]   (expected ambiguity + risk)

  Result map (the book's names first):

    * `ambiguity` — the expected ambiguity `E_q(s)[H(o|s)]`. G is a cost that is
      minimised, so lowering ambiguity is what rewards informative observations.
    * `risk` — the risk over outcomes, `KL[q(o) ‖ C]`. Drives goal-directed
      behaviour.
    * `information_gain` — `I(s;o) = H[q(o)] − E[H(o|s)] ≥ 0` (eq. 7.8), the
      epistemic value, returned for teaching. It is **not** added to G: adding it
      with a `+` sign would penalise curiosity (issue #11), and `−I + KL` would
      count `H[q(o)]` twice because `KL = −H[q(o)] − E[ln C]`. G contains `−I`
      only implicitly, inside ambiguity + risk.
    * `g` — `epistemic_weight · ambiguity + pragmatic_weight · risk`.
    * `epistemic` and `pragmatic` — the same numbers as `ambiguity` and `risk`,
      kept under their old keys for compatibility. In the book's terms they are
      not epistemic and pragmatic value: epistemic value is `information_gain`
      and pragmatic value is `E_q(o)[ln P(o|C)]` (eq. 2.6, 7.4). Likewise the
      input weights `epistemic_weight` / `pragmatic_weight` keep their names but
      scale ambiguity and risk.

  Numerically identical to `ActiveInferenceCore.DiscreteTime.expected_free_energy/5`
  (`total = ambiguity + risk`) for one belief slice; guarded by a cross-check
  test. L2 uses this skill to isolate the ambiguity term by weighting the risk
  term to zero.
  """

  use Jido.Action,
    name: "expected_free_energy",
    description: "Expected Free Energy G(π) split into expected ambiguity and risk.",
    schema: [
      predicted_states: [type: {:list, :float}, required: true],
      a_matrix: [type: {:list, {:list, :float}}, required: true],
      preference_c: [
        type: {:list, :float},
        required: true,
        doc:
          "preferred-outcome PROBABILITIES C (non-negative, sum 1), not the log-preference " <>
            "vector bundle.c / c_log; from a log vector use ActiveInferenceCore.Math.softmax(c_log)"
      ],
      epistemic_weight: [type: :float, default: 1.0, doc: "weight on the ambiguity term"],
      pragmatic_weight: [type: :float, default: 1.0, doc: "weight on the risk term"]
    ]

  alias AgentPlane.Skills.{KLDivergence, ShannonEntropy}

  @impl true
  def run(
        %{
          predicted_states: q_s,
          a_matrix: a,
          preference_c: c,
          epistemic_weight: w_eps,
          pragmatic_weight: w_prag
        },
        _ctx
      ) do
    # Predicted observations: q(o) = A · q(s)
    q_o = matmul_vec(a, q_s)

    # Risk over outcomes: KL[q(o) || C]
    risk = KLDivergence.compute(q_o, c)

    # Information gain I = H[q(o)] - E_q(s)[H[A|s]]; ambiguity = E_q(s)[H[A|s]]
    h_qo = ShannonEntropy.compute(q_o)

    expected_h_a =
      q_s
      |> Enum.with_index()
      |> Enum.reduce(0.0, fn {q_i, i}, acc ->
        # Column i of A — the likelihood over obs given state i.
        col = Enum.map(a, fn row -> Enum.at(row, i, 0.0) end)
        acc + q_i * ShannonEntropy.compute(col)
      end)

    information_gain = h_qo - expected_h_a
    ambiguity = expected_h_a

    {:ok,
     %{
       ambiguity: ambiguity,
       risk: risk,
       information_gain: information_gain,
       g: w_eps * ambiguity + w_prag * risk,
       # Old keys, same numbers (kept for compatibility; see the moduledoc).
       epistemic: ambiguity,
       pragmatic: risk
     }}
  end

  defp matmul_vec(matrix, vec) do
    Enum.map(matrix, fn row ->
      Enum.zip(row, vec) |> Enum.reduce(0.0, fn {r, v}, acc -> acc + r * v end)
    end)
  end
end
