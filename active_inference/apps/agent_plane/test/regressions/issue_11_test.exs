defmodule AgentPlane.Regressions.Issue11Test do
  @moduledoc """
  #11: the EFE skill added information gain (I = H[q(o)] - E[H(o|s)]) with a
  positive sign, so minimising G penalised curiosity. It must agree with the
  production `DiscreteTime.expected_free_energy/5` (G = ambiguity + KL risk).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Skills.ExpectedFreeEnergy

  @moduletag issue: [11]

  defp skill(a, s, c, we \\ 1.0, wp \\ 1.0) do
    {:ok, r} =
      ExpectedFreeEnergy.run(
        %{
          predicted_states: s,
          a_matrix: a,
          preference_c: c,
          epistemic_weight: we,
          pragmatic_weight: wp
        },
        %{}
      )

    r
  end

  defp core(a, s, c), do: DT.expected_free_energy([s], a, Enum.map(c, &:math.log/1))

  test "issue example: skill total equals the production EFE" do
    a = [[0.9, 0.1], [0.1, 0.9]]
    s = [0.3, 0.7]
    c = [0.1, 0.9]

    r = skill(a, s, c)
    p = core(a, s, c)

    assert_in_delta r.g, p.total, 1.0e-9
    assert_in_delta r.epistemic, hd(p.ambiguity_per_tau), 1.0e-9
    assert_in_delta r.pragmatic, hd(p.risk_per_tau), 1.0e-9
  end

  test "skill agrees with production EFE on 300 random models" do
    :rand.seed(:exsss, {11, 22, 33})

    for _ <- 1..300 do
      n_o = Enum.random(2..5)
      n_s = Enum.random(2..5)
      a = col_norm(for _ <- 1..n_o, do: for(_ <- 1..n_s, do: :rand.uniform() + 0.01))
      s = rand_dist(n_s)
      c = rand_dist(n_o)

      assert_in_delta skill(a, s, c).g, core(a, s, c).total, 1.0e-9
    end
  end

  test "lower ambiguity (more informative likelihood) lowers G, all else equal" do
    s = [0.5, 0.5]
    c = [0.5, 0.5]
    informative = [[0.95, 0.05], [0.05, 0.95]]
    ambiguous = [[0.55, 0.45], [0.45, 0.55]]

    # Same q(o) = uniform for both, same KL to C, only ambiguity differs.
    assert skill(informative, s, c).g < skill(ambiguous, s, c).g
  end

  test "information gain is reported separately and non-negative" do
    r = skill([[0.9, 0.1], [0.1, 0.9]], [0.3, 0.7], [0.1, 0.9])
    assert r.information_gain >= 0.0
  end

  # -- helpers ---------------------------------------------------------------
  defp col_norm(rows) do
    n_s = length(hd(rows))
    sums = for j <- 0..(n_s - 1), do: rows |> Enum.map(&Enum.at(&1, j)) |> Enum.sum()
    for row <- rows, do: Enum.zip_with(row, sums, &(&1 / &2))
  end

  defp rand_dist(n) do
    v = for _ <- 1..n, do: :rand.uniform() + 0.05
    z = Enum.sum(v)
    Enum.map(v, &(&1 / z))
  end
end
