defmodule AgentPlane.Regressions.Issue238239Test do
  @moduledoc """
  #238: `SophisticatedPlan.warm_start/3` reused `state.beliefs` by policy-list equality only
  (KeyError / ArithmeticError / wrong horizon with stale or shallow maps).
  #239: Perceive and the warm start averaged tau = 0 over chains the sweep never updated.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.{Perceive, SophisticatedPlan}
  alias AgentPlane.BundleBuilder

  @moduletag issue: [238, 239]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp bundle(horizon, depth) do
    actions = [:swap, :stay]

    %{
      a: [[0.9, 0.2], [0.1, 0.8]],
      b: %{swap: [[0.0, 1.0], [1.0, 0.0]], stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -3.0],
      d: [1.0, 0.0],
      e: nil,
      actions: actions,
      policies: BundleBuilder.enumerate_policies(actions, depth),
      horizon: horizon,
      policy_depth: depth,
      obs_adapter: Adapter,
      action_selection: :argmax,
      inference_path: :marginal_message_passing
    }
  end

  defp state(b, beliefs) do
    %{
      bundle: b,
      beliefs: beliefs,
      obs_history: [[1.0, 0.0]],
      marginal_state_belief: [1.0, 0.0],
      last_action: :swap,
      t: 0
    }
  end

  defp plan(st, horizon),
    do:
      SophisticatedPlan.run(
        %{horizon: horizon, tree_policy: "exhaustive", beam_width: 8, discount: 0.95},
        %{state: st}
      )

  test "#238: a shallow (2-key) stale map reused for a 4-policy request does not crash" do
    b = bundle(1, 1)
    shallow = DT.fresh_beliefs(b)
    assert map_size(shallow) == 2
    assert {:ok, out} = plan(state(b, shallow), 2)
    assert map_size(out.beliefs) == 4
  end

  test "#238: 30 stale deep keys left after a deep plan do not break a bundle-depth request" do
    deep = bundle(5, 5)
    stale = DT.fresh_beliefs(deep)
    assert map_size(stale) == 32
    b = bundle(1, 1)
    assert {:ok, out} = plan(state(b, stale), 1)
    assert map_size(out.beliefs) == 2
    assert length(out.marginal_state_belief) == 2
  end

  test "#238: chains are planned at the REQUESTED horizon, not the bundle's" do
    b = bundle(4, 2)
    st = state(b, DT.fresh_beliefs(b))
    {:ok, out} = plan(st, 2)
    assert out.beliefs |> Map.values() |> Enum.all?(&(length(&1) == 3))
  end

  test "#239: Perceive averages only the policies it swept (stale keys are dropped)" do
    b = bundle(1, 1)
    fresh = DT.fresh_beliefs(b)
    # six extra stale policy chains that put ALL mass on state 0
    stale = for k <- 2..7, into: %{}, do: {k, [[1.0, 0.0], [1.0, 0.0]]}
    st = state(b, Map.merge(fresh, stale))
    st = %{st | obs_history: [], t: -1, marginal_state_belief: [0.5, 0.5], last_action: nil}

    {:ok, params} = Perceive.validate_params(%{observation: %{obs: [0.0, 1.0]}})
    {:ok, out} = Perceive.run(params, %{state: st})

    assert map_size(out.beliefs) == 2
    # exact posterior for obs 1 under a flat prior: A[1] = [0.1, 0.8] -> [1/9, 8/9]; stale
    # state-0 mass must not leak into the marginal
    assert_in_delta Enum.at(out.marginal_state_belief, 1), 8 / 9, 1.0e-6
  end
end
