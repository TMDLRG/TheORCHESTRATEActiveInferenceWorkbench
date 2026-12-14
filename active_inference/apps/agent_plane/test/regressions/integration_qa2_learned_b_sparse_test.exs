defmodule AgentPlane.Regressions.IntegrationQa2LearnedBSparseTest do
  @moduledoc """
  A belief is never exactly zero: inference floors probabilities at about 1e-16. Learning
  B multiplied that dust into every entry, so a transition matrix with a few entries per
  column became full after one update. The planner skips zeros; without them its steps in
  the largest maze took twice as long and came close to the step limit.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.DirichletUpdateB
  alias SharedContracts.Blanket

  @n 25

  defp bundle do
    AgentPlane.BundleBuilder.for_maze(
      width: 5,
      height: 5,
      start_idx: 0,
      goal_idx: 24,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1
    )
  end

  # Nearly all mass on `peak`, with the floor everywhere else.
  defp belief(peak, floor \\ 1.0e-16),
    do: for(i <- 0..(@n - 1), do: if(i == peak, do: 1.0 - (@n - 1) * floor, else: floor))

  defp learn(bundle, from, to, action) do
    bundle =
      Map.merge(bundle, %{
        learning_enabled: true,
        prev_action: action,
        prev_marginal_state_belief: from
      })

    params = %{prior_concentration: 1.0, learning_rate: 1.0, decay: 1.0}
    context = %{state: %{bundle: bundle, marginal_state_belief: to, last_action: action}}
    {:ok, %{bundle: learned}} = DirichletUpdateB.run(params, context)
    learned
  end

  defp nonzero(m), do: m |> List.flatten() |> Enum.count(&(&1 > 0))

  test "the floor of a belief does not make the learned B dense" do
    b0 = bundle()
    learned = learn(b0, belief(0), belief(1), :move_east)
    assert nonzero(learned.b.move_east) == nonzero(b0.b.move_east)
    assert nonzero(learned.dirichlet_b_counts.move_east) == nonzero(b0.b.move_east)

    # One new, real transition adds one entry.
    again = learn(learned, belief(0), belief(7), :move_east)
    assert nonzero(again.b.move_east) == nonzero(b0.b.move_east) + 1
  end

  test "what the agent really believes is still learned, small probabilities included" do
    b0 = bundle()
    spread = belief(7, 1.0e-4)
    learned = learn(b0, belief(0), spread, :move_east)
    column = Enum.map(learned.b.move_east, &hd/1)
    assert_in_delta Enum.sum(column), 1.0, 1.0e-9
    assert Enum.at(column, 7) > 0.4
    assert_in_delta Enum.at(column, 20), 1.0e-4 / 2, 1.0e-9
  end
end
