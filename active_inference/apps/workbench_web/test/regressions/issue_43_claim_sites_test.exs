defmodule WorkbenchWeb.Regressions.Issue43ClaimSitesTest do
  @moduledoc """
  #43 / #116: the ownership claim must happen on the *real* creation path
  (`POST /studio/run_recipe` -> StudioController), not only in a test that claims
  by hand. After a recipe run starts, the creating browser owns the session and
  the agent; a different browser does not and cannot open the run. The same
  holds for the Studio New attach path (`start_attach` in `StudioLive.New`).
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Cookbook.Loader, Episode, RunOwners}
  alias WorldModels.{EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [43, 116]

  @owner_a "owner-claim-a-0123456789abcdef"
  @owner_b "owner-claim-b-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn_for(owner) do
    build_conn()
    |> Plug.Test.init_test_session(%{"owner_id" => owner})
    |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
  end

  defp start_some_recipe do
    Loader.list()
    |> Enum.map(& &1["slug"])
    |> Enum.find_value(fn slug ->
      conn = post(conn_for(@owner_a), "/studio/run_recipe", %{"recipe" => slug})

      case redirected_to(conn, 302) do
        "/studio/run/" <> sid -> sid
        _ -> nil
      end
    end)
  end

  test "StudioController claims the run for the creating browser only" do
    sid = start_some_recipe()
    assert is_binary(sid), "no cookbook recipe could be started in Studio"

    on_exit(fn ->
      case Registry.lookup(WorkbenchWeb.Episode.Registry, sid) do
        [{pid, _}] -> if Process.alive?(pid), do: Episode.stop(pid)
        _ -> :ok
      end
    end)

    assert RunOwners.owner?(sid, @owner_a)
    refute RunOwners.owner?(sid, @owner_b)

    {:ok, view, _html} = live(conn_for(@owner_b), "/studio/run/#{sid}")
    refute :sys.get_state(view.pid).socket.assigns.authorized?

    {:ok, own_view, _html} = live(conn_for(@owner_a), "/studio/run/#{sid}")
    assert :sys.get_state(own_view.pid).socket.assigns.authorized?
  end

  test "Studio New's start_attach claims the attached run for the attaching browser only" do
    aid = "agent-i116-#{System.unique_integer([:positive])}"
    {:ok, _inst, _pid} = start_tracked_agent(aid)
    :ok = RunOwners.claim_agent(aid, @owner_a)
    on_exit(fn -> Runtime.stop_agent(aid) end)

    {:ok, view, _html} = live(conn_for(@owner_a), "/studio/new?agent=#{aid}")
    render_click(view, "start_attach", %{})
    {"/studio/run/" <> sid, _flash} = assert_redirect(view)
    on_exit(fn -> stop_episode(sid) end)

    assert RunOwners.owner?(sid, @owner_a)
    refute RunOwners.owner?(sid, @owner_b)
  end

  defp stop_episode(sid) do
    case Registry.lookup(WorkbenchWeb.Episode.Registry, sid) do
      [{pid, _}] -> if Process.alive?(pid), do: Episode.stop(pid)
      _ -> :ok
    end
  end

  defp start_tracked_agent(aid) do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()
    walls = for {{c, r}, :wall} <- world.grid, do: r * world.width + c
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
        spec_id: "spec-i116"
      )

    Runtime.start_tracked_agent(
      %{
        agent_id: aid,
        spec_id: "spec-i116",
        bundle: bundle,
        blanket: blanket,
        goal_idx: goal_idx
      },
      source: :studio,
      name: aid
    )
  end
end
