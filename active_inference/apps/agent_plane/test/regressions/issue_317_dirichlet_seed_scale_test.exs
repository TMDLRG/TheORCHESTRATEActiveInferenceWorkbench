defmodule AgentPlane.Regressions.Issue317Test do
  @moduledoc """
  #317: the counts are seeded at `prior_concentration * A`, so an entry A = p holds a
  pseudo-count far below 1 and digamma of it is about -1/p·c: one eta = 0 update turned
  a valid likelihood into E[ln A] near -1_000_000. Inference uses ln E[A], the log of
  the posterior mean, so before any evidence it is exactly ln A.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [317]

  alias ActiveInferenceCore.{DiscreteTime, Math}
  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}
  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket

  # A first update that carries no evidence: the counts are exactly the seed.
  defp seeded(a, alpha0) do
    n_states = length(hd(a))

    state = %{
      bundle: %{a: a, learning_enabled: true},
      obs_history: [Math.one_hot(length(a), 0)],
      marginal_state_belief: List.duplicate(1.0 / n_states, n_states)
    }

    {:ok, %{bundle: bundle}} =
      DirichletUpdateA.run(%{prior_concentration: alpha0, learning_rate: 0.0}, %{state: state})

    bundle
  end

  defp assert_ln(bundle, a) do
    DiscreteTime.inference_log_a(bundle)
    |> List.flatten()
    |> Enum.zip(a |> Math.log_eps_mat() |> List.flatten())
    |> Enum.each(fn {learned, fixed} -> assert_in_delta learned, fixed, 1.0e-9 end)
  end

  for alpha0 <- [0.01, 0.5, 1.0] do
    test "two-state likelihood, prior_concentration #{alpha0}" do
      a = [[0.99, 0.01], [0.01, 0.99]]
      assert_ln(seeded(a, unquote(alpha0)), a)
    end

    test "shipped maze likelihood, prior_concentration #{alpha0}" do
      a =
        BundleBuilder.for_maze(
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: Blanket.maze_default(),
          horizon: 1,
          policy_depth: 1
        ).a

      assert_ln(seeded(a, unquote(alpha0)), a)
    end
  end

  test "an impossible outcome stays as impossible as under the fixed likelihood" do
    a = [[1.0, 0.0], [0.0, 1.0]]

    assert_ln(seeded(a, 1.0), a)
  end

  test "with evidence, inference uses the log of the learned mean, not the digamma form" do
    counts = [[8.0, 0.2], [2.0, 0.1]]
    bundle = %{learning_enabled: true, dirichlet_a_counts: counts}

    assert_ln(bundle, [[0.8, 2 / 3], [0.2, 1 / 3]])
  end

  test "a first B update without evidence leaves B as it was, zeros included" do
    b = [[1.0, 0.3], [0.0, 0.7]]

    state = %{
      bundle: %{
        b: %{stay: b},
        learning_enabled: true,
        prev_action: :stay,
        prev_marginal_state_belief: [0.5, 0.5]
      },
      marginal_state_belief: [0.5, 0.5],
      last_action: :stay
    }

    {:ok, %{bundle: bundle}} =
      DirichletUpdateB.run(%{prior_concentration: 1.0, learning_rate: 0.0}, %{state: state})

    assert bundle.b.stay == b
  end
end
