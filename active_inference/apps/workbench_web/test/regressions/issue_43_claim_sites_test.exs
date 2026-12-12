defmodule WorkbenchWeb.Regressions.Issue43ClaimSitesTest do
  @moduledoc """
  #43 / #116: the ownership claim must happen on the *real* creation path
  (`POST /studio/run_recipe` -> StudioController), not only in a test that claims
  by hand. After a recipe run starts, the creating browser owns the session and
  the agent; a different browser does not and cannot open the run.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{Cookbook.Loader, Episode, RunOwners}
  alias WorldModels.{EventLog.Setup, Seeds}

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
end
