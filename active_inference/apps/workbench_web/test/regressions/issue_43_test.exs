defmodule WorkbenchWeb.Regressions.Issue43Test do
  @moduledoc """
  #43: runs were global — any socket could mount another browser's
  /studio/run/:id and stop/reset it, and every session id was published in the
  global nav. Runs are now claimed by the creating browser's owner_id.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{ActiveRuns, Episode, RunOwners}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [43]

  @owner_a "owner-a-0123456789abcdef"
  @owner_b "owner-b-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    sid = "sess-i43-#{System.unique_integer([:positive])}"
    {:ok, pid} = start_episode(sid)
    :ok = RunOwners.claim(sid, @owner_a)
    on_exit(fn -> if Process.alive?(pid), do: catch_exit(Episode.stop(pid)) end)
    %{sid: sid, pid: pid}
  end

  defp conn_for(owner),
    do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner})

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "RunOwners: only the recorded owner is an owner", %{sid: sid} do
    assert RunOwners.owner?(sid, @owner_a)
    refute RunOwners.owner?(sid, @owner_b)
    refute RunOwners.owner?(sid, nil)
    refute RunOwners.owner?("nope", @owner_a)
  end

  test "the nav chip data only lists the viewer's own runs", %{sid: sid} do
    assert Enum.any?(ActiveRuns.list_for(@owner_a), &(&1.session_id == sid))
    refute Enum.any?(ActiveRuns.list_for(@owner_b), &(&1.session_id == sid))
    assert ActiveRuns.list_for(nil) == []
  end

  test "a foreign browser cannot view or drive another's run", %{sid: sid, pid: pid} do
    {:ok, view, html} = live(conn_for(@owner_b), "/studio/run/#{sid}")

    refute assigns(view).authorized?
    refute assigns(view).episode_alive?
    refute html =~ "Stop episode"

    for ev <- ["stop_episode", "reset", "step", "run_all", "archive", "trash", "detach"] do
      _ = render_hook(view, ev, %{})
    end

    assert Process.alive?(pid), "foreign socket was able to stop the episode"
    assert Episode.inspect_state(sid).steps == 0, "foreign socket stepped the episode"
  end

  test "the owner can still mount and use the run", %{sid: sid} do
    {:ok, view, _html} = live(conn_for(@owner_a), "/studio/run/#{sid}")
    assert assigns(view).authorized?
    assert assigns(view).episode_alive?
  end

  defp start_episode(session_id) do
    world = Worlds.tiny_open_goal()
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
        spec_id: "spec-i43"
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
