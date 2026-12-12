defmodule WorkbenchWeb.Regressions.Issue97AuditTest do
  @moduledoc "#97 audit: remaining client-controlled atoms in Labs / Studio.New / Studio index, and #110 path_label(\"story\")."
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [97, 110]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn,
    do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => "owner-au-0123456789abcdef"})

  test "labs ignores an unknown world and mounts with a bogus ?world_id" do
    {:ok, v, _} = live(conn(), "/labs?world_id=zzz_nope_#{System.unique_integer([:positive])}")
    _ = render_hook(v, "select_world", %{"world_id" => "zzz_nope"})
    _ = render_hook(v, "select_world", %{"world_id" => 7})
    assert Process.alive?(v.pid)
  end

  test "studio new ignores an unknown flow; studio index ignores unknown events" do
    {:ok, v, _} = live(conn(), "/studio/new")
    _ = render_hook(v, "set_flow", %{"flow" => "zzz"})
    assert Process.alive?(v.pid)

    {:ok, v, _} = live(conn(), "/studio")
    _ = render_hook(v, "nonsense", %{})
    assert Process.alive?(v.pid)
  end

  test "path_label never raises on an unknown path string" do
    assert WorkbenchWeb.LearningCatalog.path_label("story") ==
             WorkbenchWeb.LearningCatalog.path_label(:real)

    assert WorkbenchWeb.LearningCatalog.path_label("kid") ==
             WorkbenchWeb.LearningCatalog.path_label(:kid)
  end
end
