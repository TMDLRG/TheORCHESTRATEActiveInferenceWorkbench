defmodule AgentPlane.Regressions.Issue273274InstancesRaceTest do
  @moduledoc """
  #273 -- re-pointing a stale pid on read was a blind whole-row write, so a concurrent
  Stop/Archive/Trash was undone. #274 -- `reconcile_pid` trusted any locally alive pid
  (a foreign process looked like the agent) and one raced row aborted the orphan sweep.
  #275 -- `stop_agent(pid)` on a busy agent left the live directory pointing at the
  dead pid.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [273, 274, 275]
  @moduletag :capture_log

  alias AgentPlane.{BundleBuilder, Instances, JidoInstance, Runtime}
  alias SharedContracts.Blanket
  alias WorldModels.AgentRegistry

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    for {id, _} <- JidoInstance.list_agents(), do: Runtime.stop_agent(id)
    :ok
  end

  defp spec(agent_id, extra \\ %{}) do
    blanket = Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    Map.merge(%{agent_id: agent_id, bundle: bundle, blanket: blanket, goal_idx: 8}, extra)
  end

  defp await(fun, tries \\ 400) do
    cond do
      v = fun.() ->
        v

      tries == 0 ->
        flunk("condition not reached")

      true ->
        receive do
        after
          5 -> await(fun, tries - 1)
        end
    end
  end

  test "#273: a concurrent read never undoes a Stop on a row with a stale pid" do
    for i <- 1..25 do
      id = "race-273-#{i}"
      {:ok, _, old} = Runtime.start_tracked_agent(spec(id))
      Process.exit(old, :kill)
      await(fn -> (p = Runtime.whereis(id)) && p != old end)

      parent = self()

      reader =
        Task.async(fn ->
          send(parent, {:ready, :reader})
          receive do: (:go -> Instances.get(id))
        end)

      stopper =
        Task.async(fn ->
          send(parent, {:ready, :stopper})
          receive do: (:go -> Runtime.stop_tracked(id))
        end)

      assert_receive {:ready, :reader}
      assert_receive {:ready, :stopper}
      send(reader.pid, :go)
      send(stopper.pid, :go)
      Task.await(reader, 10_000)
      assert {:ok, %{state: :stopped}} = Task.await(stopper, 10_000)

      assert {:ok, %{state: :stopped}} = Instances.get(id), "iteration #{i}: stop was undone"
    end
  end

  test "#273: re-pointing a captured stale row cannot overwrite a newer lifecycle state" do
    {:ok, stale, _pid} = Runtime.start_tracked_agent(spec("cas-273"))
    {:ok, %{state: :stopped}} = Runtime.stop_tracked("cas-273")

    # the reader captured `stale` (live) before the stop landed; its repoint arrives late
    result = Instances.repoint(stale, self())

    assert %{state: :stopped, pid: nil} = result
    assert {:ok, %{state: :stopped, pid: nil}} = Instances.get("cas-273")
  end

  test "#274: a foreign alive pid in the row is replaced by the real server's pid" do
    {:ok, _, real} = Runtime.start_tracked_agent(spec("ident-274"))
    {:ok, row} = Instances.get("ident-274")
    # corrupt the row so it points at an alive but unrelated process
    foreign = spawn(fn -> receive do: (:stop -> :ok) end)

    :mnesia.dirty_write(
      {WorldModels.EventLog.Setup.instances_table(), row.agent_id, row.spec_id, row.source,
       row.recipe_slug, foreign, row.state, row.name, row.started_at_usec, row.updated_at_usec,
       row.world_id}
    )

    assert {:ok, %{pid: ^real}} = Instances.get("ident-274")
    send(foreign, :stop)
  end

  test "#274: reconcile_orphans survives rows that change state mid-sweep" do
    ids = for i <- 1..60, do: "orph-274-#{i}"
    for id <- ids, do: {:ok, _} = Instances.create(agent_id: id, spec_id: "", pid: self())

    parent = self()

    trasher =
      spawn_link(fn ->
        for id <- Enum.take(ids, 30), do: Instances.transition(id, :trashed, pid: nil)
        send(parent, :trashed)
      end)

    assert {:ok, reconciled} = Instances.reconcile_orphans()
    assert is_list(reconciled)
    assert_receive :trashed
    _ = trasher

    for id <- ids do
      assert {:ok, %{state: state}} = Instances.get(id)
      assert state in [:stopped, :trashed]
    end
  end

  test "#275: stop_agent(pid) of a busy agent still detaches its live-directory entry" do
    spec_id = "spec-275"

    {:ok, _} =
      AgentRegistry.register_spec(
        WorldModels.Spec.new(%{
          id: spec_id,
          archetype_id: "pomdp_maze",
          family_id: "POMDP",
          primary_equation_ids: [],
          bundle_params: %{},
          blanket: %{}
        })
      )

    bundle = spec("busy-275").bundle |> Map.put(:spec_id, spec_id)
    {:ok, "busy-275", pid} = Runtime.start_agent(%{spec("busy-275") | bundle: bundle})
    assert {:ok, %{pid: ^pid}} = AgentRegistry.fetch_live("busy-275")

    :sys.suspend(pid)
    Runtime.stop_agent(pid)

    assert AgentRegistry.fetch_live("busy-275") == :error
  end
end
