defmodule WorkbenchWeb.Regressions.Issue183And184Test do
  @moduledoc """
  #183 supervised/attached steps died on Jido's 5 s call timeout.
  #184 stopping a busy Episode leaked its world, calls to a dead Episode exited
       the caller, and Restart rebuilt every agent for the smallest maze.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{Instances, Runtime}
  alias WorkbenchWeb.{Episode, RunOwners, SpecCompiler}
  alias WorldModels.{AgentRegistry, EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [183, 184]
  @owner "owner-ep-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp put_env(key, value) do
    Application.put_env(:workbench_web, key, value)
    on_exit(fn -> Application.delete_env(:workbench_web, key) end)
  end

  defp compiled(maze) do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
    {:ok, blanket} = SpecCompiler.blanket(spec)
    {:ok, bundle, _} = SpecCompiler.compile(spec, maze, horizon: 1, policy_depth: 1)
    {bundle, blanket}
  end

  defp tracked(maze) do
    {bundle, blanket} = compiled(maze)
    aid = "agent-i183-#{System.unique_integer([:positive])}"

    {:ok, _, pid} =
      Runtime.start_tracked_agent(
        %{
          agent_id: aid,
          spec_id: bundle.spec_id,
          bundle: bundle,
          blanket: blanket,
          goal_idx: SpecCompiler.goal_idx(maze)
        },
        source: :studio,
        world_id: maze.id
      )

    on_exit(fn -> Runtime.stop_agent(aid) end)
    {aid, pid}
  end

  defp attached do
    {aid, agent} = tracked(Worlds.tiny_open_goal())
    {:ok, pid, sid} = Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 5)
    %{aid: aid, agent: agent, pid: pid, sid: sid, world: :sys.get_state(pid).world_pid}
  end

  defp start_opts(mode) do
    maze = Worlds.tiny_open_goal()
    {bundle, blanket} = compiled(maze)
    n = System.unique_integer([:positive])

    [
      session_id: "sess-i184-#{n}",
      maze: maze,
      blanket: blanket,
      bundle: bundle,
      agent_id: "agent-i184-#{n}",
      max_steps: 5,
      goal_idx: 5,
      mode: mode
    ]
  end

  # Resolves when the process is gone, without sleeping.
  defp await_down(pid) do
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
  end

  describe "#183" do
    test "an attached step survives an agent that needs more than 5 s" do
      e = attached()
      :sys.suspend(e.agent)
      step = Task.async(fn -> Episode.step(e.sid) end)
      # Longer than AgentServer.call's 5 s default, well inside the 30 s budget.
      assert Task.yield(step, 6_000) == nil
      :sys.resume(e.agent)
      assert {:ok, _} = Task.await(step, 20_000)
      assert Episode.inspect_state(e.sid).steps == 1
      Episode.stop_attached(e.sid)
    end

    test "an agent over budget is an error reply; the Episode and its world live on" do
      put_env(:episode_step_budget_ms, 200)
      e = attached()
      :sys.suspend(e.agent)
      assert {:error, {:agent_unavailable, {:exit, {:timeout, _}}}} = Episode.step(e.sid)
      :sys.resume(e.agent)
      assert Process.alive?(e.pid)
      assert Process.alive?(e.world)
      Episode.stop_attached(e.sid)
    end
  end

  describe "#184 stop" do
    test "a busy attached Episode is stopped with its world and lease; the agent lives" do
      put_env(:episode_stop_grace_ms, 200)
      e = attached()
      :sys.suspend(e.agent)
      step = Task.async(fn -> Episode.step(e.sid) end)
      assert Task.yield(step, 100) == nil

      assert :ok = Episode.stop_attached(e.sid)
      assert {:error, :noproc} = Task.await(step)
      await_down(e.world)
      refute Process.alive?(e.pid)
      :sys.resume(e.agent)
      assert Process.alive?(e.agent)
    end

    test "a busy supervised Episode takes its own agent and world down" do
      put_env(:episode_stop_grace_ms, 200)
      opts = start_opts(:supervised)
      {:ok, pid} = Episode.start_detached(opts)
      %{world_pid: world, agent_pid: agent} = :sys.get_state(pid)
      :sys.suspend(agent)
      step = Task.async(fn -> Episode.step(pid) end)
      assert Task.yield(step, 100) == nil
      stop = Task.async(fn -> Episode.stop(opts[:session_id]) end)
      await_down(pid)
      :sys.resume(agent)
      assert :ok = Task.await(stop, 20_000)
      await_down(world)
      await_down(agent)
      Task.await(step)
    end

    test "a crashed attached Episode does not leave its world behind" do
      e = attached()
      Process.exit(e.pid, :kill)
      await_down(e.world)
    end

    test "an Episode started by a page goes away with it, world included" do
      parent = self()

      {owner, ref} =
        spawn_monitor(fn ->
          {:ok, pid} = Episode.start_link(start_opts(:pure))
          send(parent, {:started, pid, :sys.get_state(pid).world_pid})
          receive do: (:leave -> :ok)
        end)

      assert_receive {:started, pid, world}, 5_000
      send(owner, :leave)
      assert_receive {:DOWN, ^ref, _, _, :normal}
      await_down(pid)
      await_down(world)
    end
  end

  test "#184 calls on a dead or unknown Episode return, they do not exit" do
    {:ok, pid} = Episode.start_detached(start_opts(:pure))
    assert :ok = Episode.stop(pid)

    for ref <- [pid, "no-such-session"] do
      assert {:error, :noproc} = Episode.step(ref)
      assert {:error, :noproc} = Episode.inspect_state(ref)
      assert {:error, :noproc} = Episode.reset(ref)
      assert {:error, :noproc} = Episode.reset_world(ref)
      assert :ok = Episode.stop(ref)
      assert :ok = Episode.stop_attached(ref)
    end
  end

  defp conn, do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => @owner})
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "#184 the Labs page survives its Episode crashing, on every control" do
    for event <- ["step", "reset", "stop"] do
      {:ok, view, _} = live(conn(), "/labs")
      render_hook(view, "create_episode", %{})
      pid = assigns(view).episode_pid
      Process.exit(pid, :kill)
      await_down(pid)
      render_hook(view, event, %{})
      # Step answers first and reports its result in a second update.
      render_async(view, 5_000)
      assert assigns(view).episode_pid == nil
      if event != "stop", do: assert(render(view) =~ "ended unexpectedly")
    end
  end

  test "#184 Restart rebuilds the agent for the world it was made for" do
    maze = Worlds.forked_paths()
    {aid, _} = tracked(maze)
    :ok = RunOwners.claim_agent(aid, @owner)
    {:ok, %{world_id: :forked_paths}} = Instances.get(aid)

    {:ok, view, _} = live(conn(), "/studio/agents/#{aid}")
    render_hook(view, "stop", %{})
    render_hook(view, "restart", %{})
    assert {:ok, %{state: :live}} = Instances.get(aid)

    {:ok, srv} = Runtime.state(aid)
    assert srv.agent.state.bundle.dims.n_states == maze.width * maze.height
    assert srv.agent.state.goal_idx == SpecCompiler.goal_idx(maze)
    assert :ok = Episode.check_compatibility(aid, :forked_paths)
  end

  describe "#219 a finished run gives its agent back" do
    test "another run can attach at once; the result stays readable" do
      e = attached()
      # 5 steps at most, then {:done, _}.
      assert Enum.any?(1..7, fn _ -> match?({:done, _}, Episode.step(e.sid)) end)
      assert %{steps: steps} = Episode.inspect_state(e.sid)
      assert steps > 0

      assert {:ok, next, _} =
               Episode.attach(agent_id: e.aid, world_id: :tiny_open_goal, max_steps: 2)

      # The finished run may not take the agent back while it is in use ...
      assert {:error, :already_attached} = Episode.reset(e.sid)
      assert {:error, :already_attached} = Episode.reset_world(e.sid)
      # ... but may once it is free again.
      Episode.stop_attached(next)
      await_lease_free(e.aid)
      assert {:error, :agent_beliefs_kept} = Episode.reset(e.sid)
      assert {:ok, _} = Episode.step(e.sid)

      assert {:error, :already_attached} =
               Episode.attach(agent_id: e.aid, world_id: :tiny_open_goal, max_steps: 2)
    end

    test "a finished, forgotten run ends by itself; a reset keeps it" do
      put_env(:episode_finished_ttl_ms, 300)
      e = attached()
      Enum.each(1..7, fn _ -> Episode.step(e.sid) end)
      {:error, :agent_beliefs_kept} = Episode.reset(e.sid)
      ref = Process.monitor(e.pid)
      refute_receive {:DOWN, ^ref, _, _, _}, 600

      Enum.each(1..7, fn _ -> Episode.step(e.sid) end)
      assert_receive {:DOWN, ^ref, _, _, :normal}, 5_000
      await_down(e.world)
    end
  end

  describe "#218 attach preflight" do
    test "stopped, missing and busy agents are answers" do
      {aid, _} = tracked(Worlds.tiny_open_goal())
      {:ok, _} = Runtime.stop_tracked(aid)

      assert {:error, {:agent_not_running, ^aid}} =
               Episode.check_compatibility(aid, :tiny_open_goal)

      assert {:error, {:unknown_agent, "nope"}} =
               Episode.check_compatibility("nope", :tiny_open_goal)

      {busy, pid} = tracked(Worlds.tiny_open_goal())
      :sys.suspend(pid)
      assert {:error, {:agent_busy, ^busy}} = Episode.check_compatibility(busy, :tiny_open_goal)

      :ok = RunOwners.claim_agent(busy, @owner)
      {:ok, view, _} = live(conn(), "/studio/new")
      render_hook(view, "select_world", %{"world_id" => "tiny_open_goal"})
      render_hook(view, "select_agent", %{"agent_id" => busy})
      assert render_hook(view, "start_attach", %{}) =~ "busy computing"
      :sys.resume(pid)
    end
  end

  describe "#220" do
    test "a :live row whose pid is some other process is demoted" do
      {aid, _} = tracked(Worlds.tiny_open_goal())

      {:ok, _} =
        Instances.create(agent_id: "agent-reused", spec_id: "s", pid: self(), state: :live)

      assert {:ok, ids} = Instances.reconcile_orphans()
      assert "agent-reused" in ids
      refute aid in ids
    end

    test "a supervised Episode ends when its agent is stopped, world included" do
      {:ok, pid} = Episode.start_detached(start_opts(:supervised))
      %{world_pid: world, agent_id: aid} = :sys.get_state(pid)
      Runtime.stop_agent(aid)
      await_down(pid)
      await_down(world)
    end

    test "listings do not depend on the cache having been warmed" do
      owner = "owner-cold-#{System.unique_integer([:positive])}"
      :ok = RunOwners.claim("sess-cold", owner)
      :ok = RunOwners.claim_agent("agent-cold", owner)
      :ets.delete_all_objects(RunOwners)
      assert RunOwners.session_ids_for(owner) == ["sess-cold"]
      assert RunOwners.agent_ids_for(owner) == ["agent-cold"]
    end

    test "#92 claims are as durable as the rest of the store, also on an unnamed node" do
      :ok = RunOwners.claim("sess-disc", @owner)

      assert :mnesia.table_info(:workbench_owners, :storage_type) ==
               :mnesia.table_info(:schema, :storage_type)
    end
  end

  # Registry drops a dead holder asynchronously; poll without sleeping.
  defp await_lease_free(aid) do
    assert Enum.find_value(1..200_000, fn _ ->
             Registry.lookup(WorkbenchWeb.Episode.Leases, aid) == [] or (:erlang.yield() && nil)
           end)
  end
end
