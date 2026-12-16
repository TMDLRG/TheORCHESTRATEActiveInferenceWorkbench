defmodule AgentPlane.Actions.GreedyLoudestTest do
  @moduledoc """
  Unit coverage for the GW1 greedy baseline (#116): it was previously only
  exercised by the CI-excluded `experiment_one_v2_test`.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.GreedyLoudest

  # Two states, two actions: :stay keeps the agent where it is, :move swaps the
  # states. Observation i is a direct readout of state i. log C prefers obs 1.
  defp state(q) do
    bundle = %{
      a: [[1.0, 0.0], [0.0, 1.0]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]], move: [[0.0, 1.0], [1.0, 0.0]]},
      c: [-5.0, 0.0],
      d: [1.0, 0.0],
      actions: [:stay, :move]
    }

    %{bundle: bundle, marginal_state_belief: q}
  end

  test "picks the action whose predicted observations best match log C" do
    # In state 0 the preferred observation (1) is reached by moving.
    assert {:ok, out} = GreedyLoudest.run(%{}, %{state: state([1.0, 0.0])})
    assert out.last_action == :move
    assert out.last_policy_best_idx == 1
    assert out.policy_posterior == [0.0, 1.0]
    # The belief stays about now; the move is applied by the next tick's prior.
    assert out.marginal_state_belief == [1.0, 0.0]

    # Already in the preferred state: staying wins.
    assert {:ok, out2} = GreedyLoudest.run(%{}, %{state: state([0.0, 1.0])})
    assert out2.last_action == :stay
    assert out2.policy_posterior == [1.0, 0.0]
  end

  test "falls back to D on tick 0 and leaves F/G empty so telemetry can tell it from Plan" do
    assert {:ok, out} = GreedyLoudest.run(%{}, %{state: state([])})
    assert out.last_action == :move
    assert out.last_f == [] and out.last_g == [] and out.best_policy_chain == []
  end

  test "the policy posterior is one-hot" do
    assert {:ok, out} = GreedyLoudest.run(%{}, %{state: state([0.5, 0.5])})
    assert Enum.sum(out.policy_posterior) == 1.0
    assert Enum.count(out.policy_posterior, &(&1 == 1.0)) == 1
  end
end
