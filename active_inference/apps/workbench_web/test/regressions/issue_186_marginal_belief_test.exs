defmodule WorkbenchWeb.Regressions.Issue186MarginalBeliefTest do
  @moduledoc """
  #186 — `EventLog.snapshot_at/2` documented a `marginal_state_belief` that no
  event carried, so every scrubbed Glass state showed "—". The Episode now
  publishes the posterior with `agent.perceived` and the fold keeps it.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [186]
  @moduletag :capture_log

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog
  alias WorldPlane.Worlds

  test "a scrubbed snapshot reconstructs the marginal state belief" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()
    start_idx = elem(world.start, 1) * world.width + elem(world.start, 0)
    goal_idx = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    walls =
      for {{c, r}, :wall} <- world.grid, do: r * world.width + c

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: start_idx,
        goal_idx: goal_idx,
        walls: walls,
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    {:ok, pid} =
      Episode.start_link(
        session_id: "session-186",
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: "agent-186",
        max_steps: 3,
        goal_idx: goal_idx,
        mode: :pure
      )

    drain(pid)
    :ok = Episode.stop(pid)

    perceived = EventLog.query(agent_id: "agent-186", type: "agent.perceived")
    assert perceived != []
    assert Enum.all?(perceived, &is_list(&1.data.marginal_state_belief))

    last = List.last(EventLog.query(agent_id: "agent-186", order: :asc))
    snap = EventLog.snapshot_at("agent-186", last.ts_usec)

    belief = snap.state.marginal_state_belief
    assert is_list(belief) and length(belief) == bundle.dims.n_states
    assert_in_delta Enum.sum(belief), 1.0, 1.0e-6
  end

  defp drain(pid) do
    case Episode.step(pid) do
      {:ok, _} -> drain(pid)
      _ -> :ok
    end
  end
end
