defmodule WorkbenchWeb.Regressions.Issue87And92Test do
  @moduledoc """
  #87: Labs runs were never claimed, so the creator was locked out of
  `/studio/run/:id`, saw no "Running" chip, and the episode leaked.

  #92: `RunOwners` lost every claim when its process restarted, raised while
  the table was missing, and `ActiveRuns.list_for/1` polled every run (even
  other browsers') before filtering.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{ActiveRuns, Episode, RunOwners}
  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [87, 92]

  @owner_a "owner-a-0123456789abcdef"
  @owner_b "owner-b-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn_for(owner),
    do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner})

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "#87: the Labs creator owns the run (chip + owner mount); stop releases it" do
    {:ok, view, _html} = live(conn_for(@owner_a), "/labs")
    _ = render_hook(view, "create_episode", %{})
    sid = assigns(view).session_id
    assert is_binary(sid)

    assert Enum.any?(ActiveRuns.list_for(@owner_a), &(&1.session_id == sid))
    refute Enum.any?(ActiveRuns.list_for(@owner_b), &(&1.session_id == sid))

    {:ok, run_view, _} = live(conn_for(@owner_a), "/studio/run/#{sid}")
    assert assigns(run_view).authorized?

    {:ok, foreign, _} = live(conn_for(@owner_b), "/studio/run/#{sid}")
    refute assigns(foreign).authorized?

    _ = render_hook(view, "stop", %{})
    refute RunOwners.owner?(sid, @owner_a)
  end

  test "#92: claims survive a RunOwners restart and a missing table never raises" do
    :ok = RunOwners.claim("sess-i92-a", @owner_a)
    :ok = RunOwners.claim_agent("agent-i92-a", @owner_a)

    :ok = Supervisor.terminate_child(WorkbenchWeb.Supervisor, RunOwners)

    # Process (and its ETS table) gone: deny/lookup must not raise.
    assert is_boolean(RunOwners.owner?("sess-i92-a", @owner_a))
    # The durable copy still answers (issue #220).
    assert "sess-i92-a" in RunOwners.session_ids_for(@owner_a)
    assert :ok = RunOwners.claim("sess-i92-b", @owner_a)

    {:ok, _} = Supervisor.restart_child(WorkbenchWeb.Supervisor, RunOwners)

    assert RunOwners.owner?("sess-i92-a", @owner_a)
    assert RunOwners.agent_owner?("agent-i92-a", @owner_a)
    refute RunOwners.owner?("sess-i92-a", @owner_b)
    assert "sess-i92-a" in RunOwners.session_ids_for(@owner_a)
  end

  test "#92: the chip never calls another browser's episode and sweep keeps fresh claims" do
    {:ok, pid} = start_episode("sess-i92-slow")
    :ok = RunOwners.claim("sess-i92-slow", @owner_a)
    :sys.suspend(pid)

    on_exit(fn ->
      if Process.alive?(pid) do
        :sys.resume(pid)
        Episode.stop(pid)
      end
    end)

    # Old code called :inspect_state (1 s timeout) on EVERY run before filtering.
    {us, runs} = :timer.tc(fn -> ActiveRuns.list_for(@owner_b) end)
    assert runs == []
    assert us < 400_000, "foreign viewer waited #{div(us, 1000)} ms on someone else's run"

    assert :ok = RunOwners.sweep()
    assert RunOwners.owner?("sess-i92-slow", @owner_a)
  end

  defp start_episode(session_id) do
    alias AgentPlane.BundleBuilder
    alias SharedContracts.Blanket
    world = WorldPlane.Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    walls =
      world.grid
      |> Enum.filter(fn {_, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * world.width + c end)

    start_idx = elem(world.start, 1) * world.width + elem(world.start, 0)
    goal_idx = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: start_idx,
        goal_idx: goal_idx,
        walls: walls,
        blanket: blanket,
        horizon: 2,
        policy_depth: 2,
        spec_id: "spec-i92"
      )

    Episode.start_link(
      session_id: session_id,
      maze: world,
      blanket: blanket,
      bundle: bundle,
      agent_id: "agent-#{session_id}",
      max_steps: 8,
      goal_idx: goal_idx,
      mode: :pure
    )
  end
end
