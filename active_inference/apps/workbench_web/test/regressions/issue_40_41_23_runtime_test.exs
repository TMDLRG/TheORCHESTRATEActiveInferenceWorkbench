defmodule WorkbenchWeb.Regressions.Issue40And41And23Test do
  @moduledoc """
  #40  lifecycle races (empty_trash vs restore, restart vs archive) and false
       `agent.stopped` events
  #41  one Episode per agent, no MatchError when the agent is stopped
       underneath, AgentServer pid in the live directory, boot reconciliation
  #23  Episode.stop / failed attach leaked the world process
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.{BundleBuilder, Instances, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldModels.{AgentRegistry, Bus, EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @moduletag issue: [40, 41, 23]
  @spec_id "example-l1-hello-pomdp"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp bundle do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    walls =
      world.grid
      |> Enum.filter(fn {_, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * world.width + c end)

    start_idx = elem(world.start, 1) * world.width + elem(world.start, 0)
    goal_idx = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    b =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: start_idx,
        goal_idx: goal_idx,
        walls: walls,
        blanket: blanket,
        horizon: 2,
        policy_depth: 2,
        spec_id: @spec_id
      )

    {b, blanket, goal_idx}
  end

  defp start_agent do
    aid = "agent-i40-#{System.unique_integer([:positive])}"
    {b, blanket, goal_idx} = bundle()

    {:ok, _inst, pid} =
      Runtime.start_tracked_agent(
        %{agent_id: aid, spec_id: @spec_id, bundle: b, blanket: blanket, goal_idx: goal_idx},
        source: :studio
      )

    on_exit(fn -> Runtime.stop_agent(aid) end)
    {aid, pid}
  end

  describe "#40" do
    test "empty_trash/purge never delete a row that was restored meanwhile" do
      {aid, _} = start_agent()
      {:ok, _} = Runtime.trash(aid)
      {:ok, _} = Runtime.restore(aid)

      # A stale snapshot of "trashed ids" must not delete the restored row.
      assert {:ok, []} = Instances.empty_trash([aid])
      assert {:error, :not_trashed} = Instances.purge(aid)
      assert {:ok, %{state: :stopped}} = Instances.get(aid)
    end

    test "restart racing archive never leaves a live server behind an :archived row" do
      {aid, _} = start_agent()
      {b, blanket, goal_idx} = bundle()
      {:ok, _} = Runtime.stop_tracked(aid)

      for _ <- 1..12 do
        :ok = settle_stopped(aid)

        tasks = [
          Task.async(fn ->
            Runtime.restart_tracked(aid, bundle: b, blanket: blanket, goal_idx: goal_idx)
          end),
          Task.async(fn -> Runtime.archive(aid) end)
        ]

        Task.await_many(tasks, 30_000)
        {:ok, inst} = Instances.get(aid)
        alive? = is_pid(Runtime.whereis(aid))

        case inst.state do
          :live -> assert alive?, "row says :live but no server is running"
          :archived -> refute alive?, "row says :archived but a server is still running"
          other -> flunk("unexpected state #{inspect(other)}")
        end
      end
    end

    test "agent.stopped is published once, and not at all for an agent that is not running" do
      {aid, _} = start_agent()
      :ok = Bus.subscribe_agent(aid)
      :ok = Bus.subscribe_agent("ghost-agent")

      {:ok, _} = Runtime.stop_tracked(aid)
      assert_receive {:world_event, %{type: "agent.stopped"}}, 2_000

      {:ok, _} = Runtime.stop_tracked(aid)
      :ok = Runtime.stop_agent("ghost-agent")
      refute_receive {:world_event, %{type: "agent.stopped"}}, 200
    end
  end

  describe "#41" do
    test "a second Episode cannot attach to an agent that already has one" do
      {aid, _} = start_agent()

      assert {:ok, pid, _sid} =
               Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)

      assert {:error, :already_attached} =
               Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)

      # The lease dies with the Episode.
      Episode.stop_attached(pid)
      await_lease_free(aid)

      assert {:ok, pid2, _} =
               Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)

      Episode.stop_attached(pid2)
    end

    test "stepping after the agent was stopped underneath is an error reply, not a crash" do
      {aid, _} = start_agent()
      {:ok, pid, sid} = Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)
      ref = Process.monitor(pid)
      {:ok, _} = Runtime.stop_tracked(aid)

      # The Episode may already have noticed the DOWN and stopped itself, so a
      # call that races with that exits; any of these outcomes is fine, a
      # MatchError crash is not (checked through the exit reason below).
      try do
        case Process.alive?(pid) && Episode.step(sid) do
          {:error, {:agent_unavailable, _}} -> :ok
          # Gone between the two calls: an error reply since #184, not an exit.
          {:error, :noproc} -> :ok
          false -> :ok
          other -> flunk("unexpected #{inspect(other)}")
        end
      catch
        :exit, {reason, _} when reason in [:normal, :noproc] -> :ok
      end

      # Either way the Episode ends up gone (monitor DOWN) and no crash reason.
      assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 5_000
      assert reason in [:normal, :noproc]
    end

    test "the live directory stores the AgentServer pid and reconcile drops dead rows" do
      {aid, agent_pid} = start_agent()
      assert {:ok, %{pid: ^agent_pid}} = AgentRegistry.fetch_live(aid)

      {dead, mon} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^mon, :process, ^dead, _}
      :ok = AgentRegistry.attach_live("ghost-live", @spec_id, dead)
      refute_alive_registered("ghost-live")
      assert "ghost-live" in AgentRegistry.reconcile_live()
      assert :error = AgentRegistry.fetch_live("ghost-live")
      assert {:ok, _} = AgentRegistry.fetch_live(aid)
    end

    test "boot reconciliation demotes :live rows whose process is gone" do
      {dead, mon} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^mon, :process, ^dead, _}

      {:ok, _} =
        Instances.create(agent_id: "orphan-i41", spec_id: @spec_id, pid: dead, state: :live)

      assert {:ok, ids} = Instances.reconcile_orphans()
      assert "orphan-i41" in ids
      assert {:ok, %{state: :stopped}} = Instances.get("orphan-i41")
      assert function_exported?(WorkbenchWeb.Application, :reconcile_runtime, 0)
    end
  end

  describe "#23" do
    test "a refused attach does not leak the world" do
      {aid, _} = start_agent()
      {:ok, pid, _} = Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)
      before = world_count()

      assert {:error, :already_attached} =
               Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4)

      assert world_count() == before
      Episode.stop_attached(pid)
    end

    test "Episode.stop stops the world it started" do
      {b, blanket, goal_idx} = bundle()

      {:ok, pid} =
        Episode.start_link(
          session_id: "sess-i23-#{System.unique_integer([:positive])}",
          maze: Worlds.tiny_open_goal(),
          blanket: blanket,
          bundle: b,
          agent_id: "agent-i23",
          max_steps: 4,
          goal_idx: goal_idx,
          mode: :pure
        )

      %{world_pid: world} = :sys.get_state(pid)
      assert Process.alive?(world)
      ref = Process.monitor(world)
      :ok = Episode.stop(pid)
      assert_receive {:DOWN, ^ref, :process, ^world, _}, 2_000
    end
  end

  defp settle_stopped(aid) do
    case Instances.get(aid) do
      {:ok, %{state: :stopped}} -> :ok
      {:ok, %{state: :live}} -> with {:ok, _} <- Runtime.stop_tracked(aid), do: :ok
      {:ok, %{state: :archived}} -> with {:ok, _} <- Runtime.restore(aid), do: :ok
    end
  end

  defp refute_alive_registered(aid) do
    assert {:ok, %{pid: p}} = AgentRegistry.fetch_live(aid)
    refute Process.alive?(p)
  end

  # Registry unregisters a dead owner asynchronously; poll without sleeping.
  defp await_lease_free(aid) do
    assert Enum.find_value(1..200_000, fn _ ->
             Registry.lookup(WorkbenchWeb.Episode.Leases, aid) == [] or (:erlang.yield() && nil)
           end)
  end

  defp world_count, do: Registry.count(WorldPlane.Registry)
end
