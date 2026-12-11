defmodule AgentPlane.Regressions.Issue4PriorPropagationTest do
  @moduledoc """
  Found by the PR-3 lab-team review: once the sweep honours ln D (#4), the
  tau=0 prior must be the *predictive* prior B[a_{t-1}] q_{t-1}. Feeding in the
  previous belief un-propagated (Plan) or the original point-mass D (Perceive)
  pins the belief to the start state: on corridor_turns the belief stayed on
  state 6 with p = 1.0 for 10 ticks while the agent walked 6 -> 7 -> 8.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.{Perceive, Plan}

  @moduletag issue: [4]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 3
  end

  # 3 cells in a line. :right deterministically moves s -> s+1 (last cell stays).
  # Sharp one-to-one likelihood: observation i <=> state i.
  defp bundle do
    %{
      a: [[0.97, 0.015, 0.015], [0.015, 0.97, 0.015], [0.015, 0.015, 0.97]],
      b: %{right: [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 1.0]]},
      c: [0.0, 0.0, 0.0],
      d: [1.0, 0.0, 0.0],
      e: [1.0],
      policies: [[:right]],
      horizon: 1,
      obs_adapter: Adapter,
      action_selection: :argmax
    }
  end

  defp tick(state, obs_idx) do
    obs = for i <- 0..2, do: if(i == obs_idx, do: 1.0, else: 0.0)
    {:ok, p} = Perceive.run(%{observation: %{obs: obs}, n_iters: 50}, %{state: state})
    state2 = Map.merge(state, p)
    {:ok, pl} = Plan.run(%{}, %{state: state2})
    {p.beliefs, Map.merge(state2, pl)}
  end

  defp argmax(v), do: v |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)

  test "belief follows the agent: Perceive and Plan both localise after it moves" do
    b = bundle()

    state0 = %{
      bundle: b,
      beliefs: DT.fresh_beliefs(b),
      obs_history: [],
      marginal_state_belief: [],
      last_action: nil,
      t: 0
    }

    {_, s1} = tick(state0, 0)
    assert argmax(s1.marginal_state_belief) == 0

    # The agent executed :right; the world now emits observation 1 (state 1).
    s1 = %{s1 | t: 1}
    {perceived, s2} = tick(s1, 1)
    assert argmax(hd(perceived[0])) == 1
    assert Enum.max(hd(perceived[0])) > 0.9, "Perceive pinned to the stale prior"
    assert argmax(s2.marginal_state_belief) == 1
    assert Enum.max(s2.marginal_state_belief) > 0.9

    # ... and again: observation 2 (state 2).
    s2 = %{s2 | t: 2}
    {perceived3, s3} = tick(s2, 2)
    assert argmax(hd(perceived3[0])) == 2
    assert argmax(s3.marginal_state_belief) == 2
  end

  test "Perceive and Plan agree on the posterior at t >= 1 (same prior, same model)" do
    b = bundle()

    state0 = %{
      bundle: b,
      beliefs: DT.fresh_beliefs(b),
      obs_history: [],
      marginal_state_belief: [],
      last_action: nil,
      t: 0
    }

    {_, s1} = tick(state0, 0)
    s1 = %{s1 | t: 1}
    {perceived, s2} = tick(s1, 1)

    # Plan's beliefs (after its own sweep) must equal Perceive's.
    diff =
      for {x, y} <- Enum.zip(hd(perceived[0]), hd(s2.beliefs[0])), do: abs(x - y)

    assert Enum.max(diff) < 1.0e-5
  end
end
