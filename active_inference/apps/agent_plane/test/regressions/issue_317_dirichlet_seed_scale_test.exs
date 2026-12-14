defmodule AgentPlane.Regressions.Issue317Test do
  @moduledoc """
  #317: the counts are seeded at `prior_concentration * A`, so an entry A = p holds a
  pseudo-count far below 1 and digamma of it is about -1/p·c: one eta = 0 update turned
  a valid likelihood into E[ln A] near -1_000_000. Before any evidence, the likelihood
  used for inference must stay close to ln A.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [317]

  alias ActiveInferenceCore.{DiscreteTime, Math}
  alias AgentPlane.Actions.DirichletUpdateA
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

  defp assert_close_to_ln(bundle, a) do
    DiscreteTime.inference_log_a(bundle)
    |> List.flatten()
    |> Enum.zip(a |> Math.log_eps_mat() |> List.flatten())
    |> Enum.each(fn {learned, fixed} ->
      # At most one nat more pessimistic than the fixed likelihood, never more optimistic.
      assert learned >= fixed - 1.0 - 1.0e-9, "E[ln A] #{learned} against ln A #{fixed}"
      assert learned <= fixed + 1.0e-6, "E[ln A] #{learned} against ln A #{fixed}"
    end)
  end

  for alpha0 <- [0.01, 0.5, 1.0] do
    test "two-state likelihood, prior_concentration #{alpha0}" do
      a = [[0.99, 0.01], [0.01, 0.99]]
      assert_close_to_ln(seeded(a, unquote(alpha0)), a)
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

      assert_close_to_ln(seeded(a, unquote(alpha0)), a)
    end
  end

  test "an impossible outcome stays finite and no likelier than under the fixed likelihood" do
    a = [[1.0, 0.0], [0.0, 1.0]]
    log_a = DiscreteTime.inference_log_a(seeded(a, 1.0))

    for x <- List.flatten(log_a), do: assert(x > -40.0 and x <= 1.0e-6)
    assert Enum.at(Enum.at(log_a, 0), 1) <= :math.log(1.0e-16)
  end

  test "with ample counts the expected log is the exact Dirichlet one" do
    counts = [[50.0, 2.0], [5.0, 60.0]]
    bundle = %{learning_enabled: true, dirichlet_a_counts: counts}

    assert DiscreteTime.inference_log_a(bundle) == Math.dirichlet_expected_log(counts)
  end
end
