defmodule WorkbenchWeb.Regressions.Issue236ResetWorldTest do
  @moduledoc "#236: reset_world kept the B learner's previous-episode marginal/action (phantom first transition)."
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [236]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  test "reset_world clears the B-learning transition memory but keeps learned counts" do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()
    s = elem(world.start, 1) * world.width + elem(world.start, 0)
    g = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: s,
        goal_idx: g,
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2,
        learning_enabled: true,
        action_selection: :argmax
      )

    {:ok, pid} =
      Episode.start_link(
        session_id: "i236-reset",
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: "i236-reset",
        max_steps: 10,
        goal_idx: g,
        mode: :pure,
        extra_actions: [AgentPlane.Actions.DirichletUpdateB]
      )

    {:ok, _} = Episode.step(pid)
    _ = Episode.step(pid)
    assert Map.has_key?(:sys.get_state(pid).agent.state.bundle, :prev_marginal_state_belief)

    :ok = Episode.reset_world(pid)
    agent = :sys.get_state(pid).agent.state
    refute Map.has_key?(agent.bundle, :prev_marginal_state_belief)
    refute Map.has_key?(agent.bundle, :prev_action)
  end
end
