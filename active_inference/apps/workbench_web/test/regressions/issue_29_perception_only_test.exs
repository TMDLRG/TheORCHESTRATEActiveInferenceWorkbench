defmodule WorkbenchWeb.Regressions.Issue29PerceptionOnlyTest do
  @moduledoc """
  #29 item 8 — a perception-only (HMM, `planner_mode: :none`) episode crashed on
  its first tick: Act had no action and `ActionPacket.new(action: nil)` raised.
  Item 4 — `Runtime.act/2` reported success (`{:ok, agent, nil}`) when Act failed.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [29]
  @moduletag :capture_log

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldPlane.Worlds

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp bundle(world) do
    BundleBuilder.for_maze(
      width: world.width,
      height: world.height,
      start_idx: elem(world.start, 1) * world.width + elem(world.start, 0),
      goal_idx: elem(world.goal, 1) * world.width + elem(world.goal, 0),
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1
    )
  end

  for mode <- [:pure, :supervised] do
    test "perception-only episode (#{mode}) steps without acting or crashing" do
      world = Worlds.tiny_open_goal()

      {:ok, pid} =
        Episode.start_link(
          session_id: "s-29-#{unquote(mode)}",
          maze: world,
          blanket: Blanket.maze_default(),
          bundle: bundle(world),
          agent_id: "agent-29-#{unquote(mode)}",
          max_steps: 3,
          goal_idx: 0,
          mode: unquote(mode),
          planner_mode: :none
        )

      assert {:ok, %{action: nil}} = Episode.step(pid)
      assert {:ok, %{action: nil}} = Episode.step(pid)
      Episode.stop(pid)
    end
  end

  test "Runtime.act/2 returns an error when there is no action to emit" do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    {:ok, "agent-29-act", _pid} =
      Runtime.start_agent(%{
        agent_id: "agent-29-act",
        bundle: bundle(world),
        blanket: blanket,
        goal_idx: 0
      })

    assert {:error, _} = Runtime.act("agent-29-act")
    Runtime.stop_agent("agent-29-act")
  end
end
