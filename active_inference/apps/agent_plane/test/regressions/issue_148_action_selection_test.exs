defmodule AgentPlane.Regressions.Issue148Test do
  @moduledoc """
  #148 / #6: `BundleBuilder.for_maze/1` silently dropped `:action_selection`, so
  `action_selection: :argmax` was ignored and every maze run was a stochastic
  sample. Also `cmd/2` purity: with `:sample` the same bundle/beliefs/obs must
  give the same action (the RNG is now a pure function of a bundle seed + inputs).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}

  @moduletag issue: [148, 6]

  defp maze(opts) do
    BundleBuilder.for_maze(
      Keyword.merge(
        [
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: %{action_vocabulary: [:move_north, :move_south]},
          horizon: 2,
          policy_depth: 2
        ],
        opts
      )
    )
  end

  test "for_maze forwards :action_selection" do
    assert maze(action_selection: :argmax).action_selection == :argmax
    assert maze(action_selection: :sample).action_selection == :sample
  end

  test "for_maze rejects an unknown :action_selection" do
    assert_raise ArgumentError, fn -> maze(action_selection: :nope) end
  end

  test "every builder carries :action_selection" do
    for b <- [
          Birdsong.build(action_selection: :argmax, horizon: 1, policy_depth: 1),
          CueTask.build(action_selection: :sample),
          Meadow.simple(width: 4, height: 4, preferred_token: :t1, action_selection: :argmax)
        ] do
      assert b.action_selection in [:argmax, :sample]
    end
  end

  for mode <- [:argmax, :sample] do
    test "#{mode}: 30 identical choose_action calls give one identical result" do
      b = maze(action_selection: unquote(mode))
      beliefs = DT.fresh_beliefs(b)
      obs = [List.replace_at(List.duplicate(0.0, length(b.a)), 0, 1.0)]

      results =
        for _ <- 1..30 do
          r = DT.choose_action(b, beliefs, obs, -1)
          {r.action, r.telemetry.best_policy_index}
        end

      assert length(Enum.uniq(results)) == 1
    end
  end

  test "different :rng_seed values may pick different policies (sampling still stochastic across seeds)" do
    b = maze(action_selection: :sample)
    beliefs = DT.fresh_beliefs(b)
    obs = [List.replace_at(List.duplicate(0.0, length(b.a)), 0, 1.0)]

    picks =
      for seed <- 1..30 do
        DT.choose_action(Map.put(b, :rng_seed, seed), beliefs, obs, -1).telemetry.best_policy_index
      end

    assert length(Enum.uniq(picks)) > 1
  end
end
