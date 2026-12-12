defmodule WorkbenchWeb.Regressions.Issue274SupervisedTeardownTest do
  @moduledoc """
  #274 -- a supervised Episode stopped only the AgentServer pid it had captured; if the
  agent had been killed and restarted by its supervisor, the restarted server survived
  untracked after the Episode ended.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [274]
  @moduletag :capture_log

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldPlane.Worlds

  test "stopping a supervised Episode stops the (restarted) agent too" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: elem(world.start, 1) * world.width + elem(world.start, 0),
        goal_idx: elem(world.goal, 1) * world.width + elem(world.goal, 0),
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    {:ok, pid} =
      Episode.start_link(
        session_id: "s-274",
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: "agent-274",
        max_steps: 3,
        goal_idx: 0,
        mode: :supervised
      )

    old = Runtime.whereis("agent-274")
    assert is_pid(old)
    ref = Process.monitor(pid)
    Process.exit(old, :kill)

    # the Episode notices the dead agent and stops itself
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 5_000

    # ...and must not leave the supervisor's restarted agent behind
    deadline = System.monotonic_time(:millisecond) + 5_000
    wait_gone("agent-274", deadline)
    assert Runtime.whereis("agent-274") == nil
  end

  defp wait_gone(id, deadline) do
    cond do
      Runtime.whereis(id) == nil ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        :timeout

      true ->
        receive do
        after
          10 -> wait_gone(id, deadline)
        end
    end
  end
end
