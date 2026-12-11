defmodule AgentPlane.Regressions.Issue5Test do
  @moduledoc """
  #5: `horizon > policy_depth` crashed planning (`KeyError: key nil`) and, in the
  sweep, silently dropped the transition message for the steps past the policy.
  Shared rule now: a policy shorter than the horizon repeats its LAST action,
  identically in the sweep, the VFE and the rollout; a policy longer than the
  horizon simply has unused tail actions.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [5]

  defp maze(opts) do
    BundleBuilder.for_maze(
      Keyword.merge(
        [
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: %{action_vocabulary: [:move_north, :move_south, :move_east, :move_west]},
          action_selection: :argmax
        ],
        opts
      )
    )
  end

  defp builder(:maze), do: &maze/1
  defp builder(:birdsong), do: &Birdsong.build/1
  defp builder(:cue_task), do: &CueTask.build/1

  defp builder(:meadow_simple),
    do: fn o -> Meadow.simple(Keyword.merge([width: 4, height: 4, preferred_token: :t1], o)) end

  # Birdsong at depth 3 enumerates hundreds of policies (~40 s a tick); depth <= 2
  # still covers horizon > depth and depth > horizon without risking the timeout.
  for name <- [:maze, :birdsong, :cue_task, :meadow_simple],
      h <- 1..3,
      d <- 1..if(name == :birdsong, do: 2, else: 3) do
    test "#{name}: horizon=#{h} policy_depth=#{d} plans without crashing, chain has horizon+1 states" do
      bundle = builder(unquote(name)).(horizon: unquote(h), policy_depth: unquote(d))
      beliefs = DT.fresh_beliefs(bundle)

      assert Enum.all?(beliefs, fn {_, chain} -> length(chain) == unquote(h) + 1 end)

      obs = List.replace_at(List.duplicate(0.0, length(bundle.a)), 0, 1.0)
      r = DT.choose_action(bundle, beliefs, [obs], -1)

      assert not is_nil(r.action)
      assert length(r.policy_posterior) == length(bundle.policies)
      assert Enum.all?(r.policy_posterior, &(is_float(&1) and &1 >= 0.0))
    end
  end

  test "padding rule: steps past the policy repeat its last action in rollout AND sweep" do
    b = %{go: [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 1.0]]}
    d = [1.0, 0.0, 0.0]

    # horizon 3, policy of depth 1: s1 = B d, s2 = B s1, s3 = B s2 (same action).
    chain = DT.rollout_forward(d, [:go], b, 3)
    assert length(chain) == 4
    assert chain |> Enum.map(&Enum.find_index(&1, fn x -> x > 0.99 end)) == [0, 1, 2, 2]

    # the sweep must keep those later states supported (no uniform collapse):
    # with no observation the chain stays the deterministic prediction.
    a = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]]
    out = DT.sweep_state_beliefs(%{0 => chain}, [[:go]], b, a, [[1.0, 0.0, 0.0]], d, 5)
    [_, s1, s2, s3] = out[0]
    assert Enum.find_index(s1, &(&1 > 0.9)) == 1
    assert Enum.find_index(s2, &(&1 > 0.9)) == 2
    assert Enum.find_index(s3, &(&1 > 0.9)) == 2

    for s <- [s1, s2, s3],
        do: assert(M.dot(s, s) > 0.8, "collapsed toward uniform: #{inspect(s)}")
  end

  test "horizon 0 gives just the prior (no descending range, #28 item 4)" do
    assert DT.rollout_forward([1.0, 0.0], [:go], %{go: [[1.0, 0.0], [0.0, 1.0]]}, 0) == [
             [1.0, 0.0]
           ]
  end
end
