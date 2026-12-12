defmodule AgentPlane.Regressions.Issue154BeamWidthTest do
  @moduledoc """
  #154 (direct-call side): `SophisticatedPlan.run/2` did not bound `beam_width`. 0 kept no policy
  and a negative value made `Enum.take` keep the WORST prefixes.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.SophisticatedPlan
  alias AgentPlane.BundleBuilder

  @moduletag issue: [154]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp state do
    actions = [:swap, :stay]

    b = %{
      a: [[0.9, 0.2], [0.1, 0.8]],
      b: %{swap: [[0.0, 1.0], [1.0, 0.0]], stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -3.0],
      d: [1.0, 0.0],
      e: nil,
      actions: actions,
      policies: BundleBuilder.enumerate_policies(actions, 2),
      horizon: 2,
      policy_depth: 2,
      obs_adapter: Adapter,
      action_selection: :argmax
    }

    %{
      bundle: b,
      beliefs: ActiveInferenceCore.DiscreteTime.fresh_beliefs(b),
      obs_history: [[1.0, 0.0]],
      marginal_state_belief: [1.0, 0.0],
      last_action: :swap,
      t: 0
    }
  end

  defp run(width) do
    SophisticatedPlan.run(
      %{horizon: 3, tree_policy: "beam", beam_width: width, discount: 0.95},
      %{state: state()}
    )
  end

  test "beam_width 0 and negatives behave like width 1 (best prefix, never empty)" do
    {:ok, one} = run(1)

    for w <- [0, -3, -100] do
      assert {:ok, out} = run(w)
      assert map_size(out.beliefs) >= 1
      assert out.last_policies == one.last_policies
      assert out.last_action == one.last_action
    end
  end

  test "a negative width does not keep the worst prefixes" do
    {:ok, one} = run(1)
    {:ok, neg} = run(-3)
    assert neg.last_policies == one.last_policies
  end
end
