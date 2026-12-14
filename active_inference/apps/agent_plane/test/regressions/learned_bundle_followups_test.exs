defmodule AgentPlane.Regressions.LearnedBundleFollowupsTest do
  @moduledoc """
  Follow-ups to #316 / #317 for bundles that are learning A: the beam must score
  the same EFE the exhaustive planner does, and with gamma_a != 1 a likelihood
  with no evidence yet must infer exactly like the fixed one.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.{DiscreteTime, Math}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Actions.{Plan, SophisticatedPlan}
  alias SharedContracts.Blanket

  defp learned_state do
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
        action_selection: :argmax,
        learning_enabled: true
      )

    # Uneven, low counts: the two ambiguity measures differ a lot here.
    counts =
      bundle.a
      |> Enum.map(fn row ->
        row |> Enum.with_index() |> Enum.map(fn {x, s} -> x * (0.5 + s) end)
      end)

    bundle = Map.put(bundle, :dirichlet_a_counts, counts)
    agent = ActiveInferenceAgent.fresh("followup", bundle, Blanket.maze_default())
    %{agent.state | obs_history: [Math.one_hot(length(bundle.a), 35)]}
  end

  test "on a learned bundle the beam scores exactly the exhaustive planner's G" do
    st = learned_state()
    params = %{horizon: 2, tree_policy: "beam", beam_width: 4, discount: 1.0}

    {:ok, full} = Plan.run(%{}, %{state: st})
    scores = SophisticatedPlan.score_prefixes(st, params, st.bundle.policies)

    Enum.zip_with(scores, full.last_g, &assert_in_delta(&1, &2, 1.0e-9))
  end

  for gamma <- [0.1, 1.0, 4.0] do
    test "with gamma_a #{gamma} an unlearned likelihood infers like the fixed one" do
      a = [[0.8, 1.0, 0.2], [0.2, 0.0, 0.3], [0.0, 0.0, 0.5]]
      bundle = %{a: a, b: %{stay: [[1.0]]}, gamma_a: unquote(gamma), learning_enabled: true}

      fixed = DiscreteTime.apply_precision(bundle).a |> Math.log_eps_mat()
      learned = DiscreteTime.inference_log_a(Map.put(bundle, :dirichlet_a_counts, a))

      Enum.zip_with(List.flatten(learned), List.flatten(fixed), fn x, y ->
        assert_in_delta x, y, 1.0e-9
      end)
    end
  end
end
