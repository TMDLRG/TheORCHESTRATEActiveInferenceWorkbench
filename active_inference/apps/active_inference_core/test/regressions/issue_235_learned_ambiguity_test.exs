defmodule ActiveInferenceCore.Regressions.Issue235Test do
  @moduledoc """
  #235: with a learned (Dirichlet) A the sweep/VFE use the learned counts but the EFE ambiguity used
  H(E[A]); the planner optimised a different functional than the one it reported. The
  ambiguity is now the Dirichlet-EXPECTED entropy E[H(A_.j)].
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [235]

  # Brute force: E[H] for a two-category Dirichlet = Beta(a, b), by midpoint quadrature.
  defp beta_expected_entropy(a, b) do
    n = 40_000

    {num, den} =
      for i <- 0..(n - 1), reduce: {0.0, 0.0} do
        {num, den} ->
          p = (i + 0.5) / n
          dens = :math.exp((a - 1) * :math.log(p) + (b - 1) * :math.log(1 - p))
          h = -(p * :math.log(p) + (1 - p) * :math.log(1 - p))
          {num + dens * h, den + dens}
      end

    num / den
  end

  test "dirichlet_expected_entropy matches brute-force quadrature on a Beta column" do
    counts = [[1.0, 6.0], [2.0, 3.0]]
    ent = M.dirichlet_expected_entropy(counts)
    assert_in_delta Enum.at(ent, 0), beta_expected_entropy(1.0, 2.0), 1.0e-3
    assert_in_delta Enum.at(ent, 1), beta_expected_entropy(6.0, 3.0), 1.0e-3
  end

  test "expected entropy is strictly below H(E[A]) (Jensen) at low counts" do
    counts = [[1.0], [1.0], [1.0]]
    mean = counts |> M.transpose() |> Enum.map(&M.normalise/1) |> M.transpose()
    [h_mean] = M.ambiguity_vector(mean)
    [h_exp] = M.dirichlet_expected_entropy(counts)
    assert h_exp < h_mean
  end

  test "choose_action's EFE ambiguity uses the expected entropy in learning mode" do
    counts = [[1.0, 4.0], [1.0, 1.0]]
    a = counts |> M.transpose() |> Enum.map(&M.normalise/1) |> M.transpose()

    bundle = %{
      a: a,
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -1.0],
      d: [0.5, 0.5],
      e: nil,
      policies: [[:stay]],
      horizon: 1,
      learning_enabled: true,
      dirichlet_a_counts: counts,
      action_selection: :argmax
    }

    r = DT.choose_action(bundle, DT.fresh_beliefs(bundle), [M.one_hot(2, 0)], 0)
    [%{ambiguity_per_tau: [amb]}] = r.efe_per_policy
    chain1 = hd(Map.values(r.beliefs)) |> Enum.at(1)
    expected = M.dot(M.dirichlet_expected_entropy(counts), chain1)
    assert_in_delta amb, expected, 1.0e-9

    off =
      DT.choose_action(
        %{bundle | learning_enabled: false},
        DT.fresh_beliefs(bundle),
        [M.one_hot(2, 0)],
        0
      )

    [%{ambiguity_per_tau: [amb_off]}] = off.efe_per_policy

    assert_in_delta amb_off,
                    M.dot(M.ambiguity_vector(a), hd(Map.values(off.beliefs)) |> Enum.at(1)),
                    1.0e-9
  end

  test "with gamma_a != 1 the learned ambiguity is still E[H] of the raw counts (no fallback)" do
    # The comment in choose_action says so (#10 note): the counts have no
    # precision-weighted Dirichlet, so gamma_a does not reach the ambiguity.
    counts = [[1.0, 4.0], [1.0, 1.0]]
    a = counts |> M.transpose() |> Enum.map(&M.normalise/1) |> M.transpose()

    bundle = %{
      a: a,
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -1.0],
      d: [0.5, 0.5],
      e: nil,
      policies: [[:stay]],
      horizon: 1,
      learning_enabled: true,
      dirichlet_a_counts: counts,
      gamma_a: 2.0,
      action_selection: :argmax
    }

    r = DT.choose_action(bundle, DT.fresh_beliefs(bundle), [M.one_hot(2, 0)], 0)
    [%{ambiguity_per_tau: [amb]}] = r.efe_per_policy
    chain1 = hd(Map.values(r.beliefs)) |> Enum.at(1)
    assert_in_delta amb, M.dot(M.dirichlet_expected_entropy(counts), chain1), 1.0e-9

    # ...and not the mean-based vector of the gamma_a-weighted A.
    weighted = DT.apply_precision(bundle).a
    refute_in_delta amb, M.dot(M.ambiguity_vector(weighted), chain1), 1.0e-3
  end
end
