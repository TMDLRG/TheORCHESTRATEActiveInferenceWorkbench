defmodule AgentPlane.Skills.ExpectedFreeEnergy do
  @moduledoc """
  EFE decomposition (eq 2.6 / 4.10), with `C` the `preference_c` input.

  `preference_c` is a **probability distribution** over observations
  (non-negative entries that sum to 1), not the log-preference vector the rest
  of the project calls `c` (`bundle.c`, the `c_log` argument of
  `ActiveInferenceCore.DiscreteTime.expected_free_energy/5`). Convert a log
  vector with `ActiveInferenceCore.Math.softmax(c_log)` (exponentiate, then
  normalise); go back with `Enum.map(preference_c, &:math.log/1)`. A log C
  (negative entries) or an unnormalised C is not a distribution, and `run/2`
  raises `ArgumentError` for it (`KLDivergence.compute/2`, issue #142) rather than
  return a meaningless risk (issue #11).

      G(π) = E_q(s)[ H[P(o|s)] ] + KL[ q(o) ‖ C ]   (ambiguity + risk)

    * **Epistemic (`epistemic`)** — the *ambiguity* `E_q(s)[H(o|s)]`. G is a
      cost that is minimised, so lowering ambiguity is what rewards
      informative observations (curiosity). Reported as `ambiguity` too.
    * **Pragmatic (`pragmatic`)** — the *risk* `KL[q(o) ‖ C]`. Drives
      goal-directed behaviour.
    * `information_gain` — `I(s;o) = H[q(o)] − E[H(o|s)] ≥ 0`, returned for
      teaching. It is **not** added to G: adding it with a `+` sign would
      penalise curiosity (issue #11), and `−I + KL` would count `H[q(o)]`
      twice because `KL = −H[q(o)] − E[ln C]`.

  Numerically identical to `ActiveInferenceCore.DiscreteTime.expected_free_energy/5`
  (`total = ambiguity + risk`) for one belief slice; guarded by a cross-check
  test. L2 uses this skill to isolate the epistemic term by weighting the
  pragmatic term to zero.
  """

  use Jido.Action,
    name: "expected_free_energy",
    description: "Expected Free Energy G(π) split into epistemic and pragmatic terms.",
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
      epistemic_weight: [type: :float, default: 1.0],
      pragmatic_weight: [type: :float, default: 1.0]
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

    # Pragmatic: KL[q(o) || C]
    pragmatic = KLDivergence.compute(q_o, c)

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
       epistemic: ambiguity,
       ambiguity: ambiguity,
       information_gain: information_gain,
       pragmatic: pragmatic,
       g: w_eps * ambiguity + w_prag * pragmatic
     }}
  end

  defp matmul_vec(matrix, vec) do
    Enum.map(matrix, fn row ->
      Enum.zip(row, vec) |> Enum.reduce(0.0, fn {r, v}, acc -> acc + r * v end)
    end)
  end
end
