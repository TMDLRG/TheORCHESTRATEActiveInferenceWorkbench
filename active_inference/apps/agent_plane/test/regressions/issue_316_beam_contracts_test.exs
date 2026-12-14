defmodule AgentPlane.Regressions.Issue316Test do
  @moduledoc """
  #316: beam pruning scored prefixes from the pre-observation prior, always added
  ambiguity, and paired the habit prior E with policies by list position. Each made
  the beam pick a different first action from the exhaustive planner.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [316]

  alias ActiveInferenceCore.Math
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Actions.{Plan, SophisticatedPlan}
  alias SharedContracts.Blanket

  # 3x3 maze, start 0, goal 8, a wall at 1, uniform prior, one observation (35).
  defp state(overrides \\ %{}) do
    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [1],
        blanket: Blanket.maze_default(),
        horizon: 2,
        policy_depth: 2,
        action_selection: :argmax
      )

    n = length(bundle.d)
    bundle = Map.merge(%{bundle | d: List.duplicate(1.0 / n, n)}, overrides)
    agent = ActiveInferenceAgent.fresh("i316", bundle, Blanket.maze_default())
    %{agent.state | obs_history: [Math.one_hot(length(bundle.a), 35)]}
  end

  defp exhaustive(state) do
    {:ok, r} = Plan.run(%{}, %{state: state})
    r.last_action
  end

  defp beam(state, width) do
    params = %{horizon: 2, tree_policy: "beam", beam_width: width, discount: 0.95}
    {:ok, r} = SophisticatedPlan.run(params, %{state: state})
    r
  end

  # A habit so strong that it decides the action, on one policy.
  defp habit(policy) do
    %{policies: policies} = state().bundle
    %{e: Enum.map(policies, &if(&1 == policy, do: 1.0e9, else: 1.0))}
  end

  test "pruning starts from the posterior over the current state" do
    st = state()

    assert beam(st, 3).last_action == exhaustive(st)
  end

  test "efe_ambiguity: false also applies to pruning" do
    st = state(%{efe_ambiguity: false})

    assert beam(st, 1).last_action == exhaustive(st)
  end

  for width <- [3, 8, 16], action <- [:move_north, :move_west] do
    test "the habit prior follows its policy (beam width #{width}, habit #{action})" do
      st = state(habit([unquote(action), unquote(action)]))

      assert exhaustive(st) == unquote(action)
      assert beam(st, unquote(width)).last_action == unquote(action)
    end
  end

  test "a full-width beam gives each policy the same posterior as the exhaustive planner" do
    st = state(habit([:move_east, :move_south]))
    {:ok, full} = Plan.run(%{}, %{state: st})
    pruned = beam(st, 16)

    want = st.bundle.policies |> Enum.zip(full.policy_posterior) |> Map.new()

    for {policy, p} <- Enum.zip(pruned.last_policies, pruned.policy_posterior) do
      assert_in_delta p, Map.fetch!(want, policy), 1.0e-9
    end
  end

  # A policy with E = 0 is impossible: the beam must not keep only forbidden
  # prefixes, however much better their G is.
  for {label, opts, gamma, e} <- [
        {"high gamma_g", [preference_strength: 4.0], 30.0, [0.0, 0.0, 1.0, 1.0]},
        {"strong preference", [preference_strength: 40.0], 4.0, [0.0, 1.0, 0.0, 0.0]}
      ],
      width <- [1, 2] do
    test "a forbidden habit is never chosen (#{label}, width #{width})" do
      bundle =
        AgentPlane.BundleBuilder.CueTask.build([policy_depth: 1] ++ unquote(opts))
        |> Map.merge(%{e: unquote(e), gamma_g: unquote(gamma)})

      agent = ActiveInferenceAgent.fresh("i316-e0", bundle, Blanket.maze_default())
      st = %{agent.state | obs_history: [Math.one_hot(length(bundle.a), 0)]}
      params = %{horizon: 1, tree_policy: "beam", beam_width: unquote(width), discount: 0.95}

      {:ok, full} = Plan.run(%{}, %{state: st})
      {:ok, pruned} = SophisticatedPlan.run(params, %{state: st})

      allowed = for {policy, p} <- Enum.zip(bundle.policies, unquote(e)), p > 0, do: policy

      assert Enum.all?(pruned.last_policies, &(&1 in allowed))
      assert pruned.last_action == full.last_action
    end
  end
end
