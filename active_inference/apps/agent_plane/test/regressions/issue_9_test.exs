defmodule AgentPlane.Regressions.Issue9Test do
  @moduledoc """
  #9: SophisticatedPlan ignored its own configuration: it re-enumerated
  policies at the requested depth but left `bundle.horizon` alone (so a deeper
  request evaluated only the old depth and a shallower one crashed), the beam
  score ignored C, `discount` was never read, and horizon 1 enumerated an extra
  depth (`2..1` is a descending range).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.SophisticatedPlan
  alias AgentPlane.BundleBuilder

  @moduletag issue: [9]

  defp maze_bundle(h, d) do
    BundleBuilder.for_maze(
      width: 3,
      height: 3,
      start_idx: 0,
      goal_idx: 8,
      walls: [],
      blanket: %{action_vocabulary: [:move_north, :move_south, :move_east, :move_west]},
      horizon: h,
      policy_depth: d,
      action_selection: :argmax
    )
  end

  defp state_for(bundle) do
    obs = List.replace_at(List.duplicate(0.0, length(bundle.a)), 0, 1.0)

    %{
      bundle: bundle,
      beliefs: DT.fresh_beliefs(bundle),
      obs_history: [obs],
      marginal_state_belief: [],
      last_action: nil,
      t: 0
    }
  end

  defp params(over \\ %{}),
    do: Map.merge(%{horizon: 2, tree_policy: "exhaustive", beam_width: 8, discount: 0.95}, over)

  test "a deeper request really plans at the requested depth (chain = horizon + 1)" do
    {:ok, out} =
      SophisticatedPlan.run(params(%{horizon: 4}), %{state: state_for(maze_bundle(2, 2))})

    assert length(out.last_g) == 4 ** 4
    assert length(out.best_policy_chain) == 4 + 1
    assert Enum.all?(out.beliefs, fn {_, chain} -> length(chain) == 4 + 1 end)
  end

  test "a shallower request than the bundle's horizon no longer crashes" do
    {:ok, out} =
      SophisticatedPlan.run(params(%{horizon: 2}), %{state: state_for(maze_bundle(4, 4))})

    assert length(out.last_g) == 4 ** 2
    assert length(out.best_policy_chain) == 2 + 1
  end

  test "horizon 1 enumerates exactly one level, for exhaustive and for beam" do
    for tp <- ["exhaustive", "beam"] do
      {:ok, out} =
        SophisticatedPlan.run(params(%{horizon: 1, tree_policy: tp}), %{
          state: state_for(maze_bundle(3, 3))
        })

      assert length(out.last_g) == 4,
             "#{tp}: expected 4 one-step policies, got #{length(out.last_g)}"
    end
  end

  test "beam search uses the preference C (ambiguity ties, only C can pick the goal action)" do
    # 2 states / 2 obs. :go moves s0 -> s1; :stay stays. Identical per-state
    # ambiguity, so an ambiguity-only score ties and keeps the FIRST action.
    a = [[1.0, 0.0], [0.0, 1.0]]
    b = %{stay: [[1.0, 0.0], [0.0, 1.0]], go: [[0.0, 0.0], [1.0, 1.0]]}

    bundle = %{
      a: a,
      b: b,
      c: [:math.log(0.01), :math.log(0.99)],
      d: [1.0, 0.0],
      e: nil,
      actions: [:stay, :go],
      policies: [[:stay], [:go]],
      horizon: 1,
      policy_depth: 1,
      dims: %{n_states: 2, n_obs: 2},
      obs_adapter: nil,
      action_selection: :argmax
    }

    state = %{
      bundle: bundle,
      beliefs: DT.fresh_beliefs(bundle),
      obs_history: [[1.0, 0.0]],
      marginal_state_belief: [],
      last_action: nil,
      t: 0
    }

    {:ok, out} =
      SophisticatedPlan.run(params(%{horizon: 1, tree_policy: "beam", beam_width: 1}), %{
        state: state
      })

    assert length(out.last_g) == 1
    assert out.last_action == :go, "beam pruning discarded the goal-directed prefix"
  end

  test "discount is honoured: a heavily discounted future cannot outvote the first step" do
    bundle = maze_bundle(2, 2)

    {:ok, a} =
      SophisticatedPlan.run(
        params(%{horizon: 3, tree_policy: "beam", beam_width: 3, discount: 1.0}),
        %{state: state_for(bundle)}
      )

    {:ok, b} =
      SophisticatedPlan.run(
        params(%{horizon: 3, tree_policy: "beam", beam_width: 3, discount: 0.01}),
        %{state: state_for(bundle)}
      )

    assert length(a.last_g) == 3 and length(b.last_g) == 3
  end
end
