defmodule AgentPlane.Regressions.EpisodeBoundaryTest do
  @moduledoc """
  The world went back to its start between episodes but the agent kept believing it stood on
  the goal. It then navigated, and credited what it saw, from the wrong tile.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder, ObsAdapter}
  alias AgentPlane.Actions.{BeginEpisode, DirichletUpdateA, DirichletUpdateB, Plan}
  alias SharedContracts.Blanket

  defp agent do
    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 3,
        goal_idx: 5,
        walls: [0, 1, 2, 6, 7, 8],
        blanket: Blanket.maze_default(),
        horizon: 2,
        policy_depth: 2,
        learning_enabled: true
      )

    ActiveInferenceAgent.fresh("episode-boundary", bundle, Blanket.maze_default(), goal_idx: 5)
  end

  # An agent that ended its episode sure it is on the goal, having learned something.
  defp finished do
    a = agent()
    on_goal = for i <- 0..8, do: if(i == 5, do: 1.0, else: 0.0)
    obs = ActiveInferenceCore.Math.one_hot(ObsAdapter.n_obs(), 0)

    a = %{
      a
      | state: %{
          a.state
          | marginal_state_belief: on_goal,
            last_action: :move_east,
            obs_history: [obs],
            t: 7
        }
    }

    {a, _} = ActiveInferenceAgent.cmd(a, [DirichletUpdateA, DirichletUpdateB])
    {a, _} = ActiveInferenceAgent.cmd(a, Plan)
    a
  end

  test "a new episode starts from D and keeps the learned model" do
    old = finished()
    {new, dirs} = ActiveInferenceAgent.cmd(old, BeginEpisode)
    assert dirs == []

    assert new.state.marginal_state_belief == new.state.bundle.d
    assert AgentPlane.Prior.predictive(new.state) == new.state.bundle.d
    assert new.state.last_action == nil
    assert new.state.obs_history == []
    assert new.state.t == -1
    assert new.state.policy_posterior == []

    assert new.state.bundle.a == old.state.bundle.a
    assert new.state.bundle.dirichlet_a_counts == old.state.bundle.dirichlet_a_counts
    refute Map.has_key?(new.state.bundle, :prev_marginal_state_belief)
    refute Map.has_key?(new.state.bundle, :prev_action)
  end

  test "each episode draws its actions anew" do
    {one, _} = ActiveInferenceAgent.cmd(finished(), BeginEpisode)
    {two, _} = ActiveInferenceAgent.cmd(one, BeginEpisode)
    seeds = for a <- [finished(), one, two], do: a.state.bundle.rng_seed
    assert Enum.uniq(seeds) == seeds
  end

  test "it is pure" do
    old = finished()

    assert ActiveInferenceAgent.cmd(old, BeginEpisode) ==
             ActiveInferenceAgent.cmd(old, BeginEpisode)
  end
end
