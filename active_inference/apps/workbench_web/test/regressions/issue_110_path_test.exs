defmodule WorkbenchWeb.Regressions.Issue110PathTest do
  @moduledoc "#110: the learning path chosen in the hub was ignored by the next LiveView mounted over the same connection."
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [110]

  test "a path picked in the hub applies to a chapter mounted afterwards" do
    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{
        "owner_id" => "owner-pp-#{System.unique_integer([:positive])}-0123456789"
      })

    {:ok, hub, _} = live(conn, "/learn")
    _ = render_hook(hub, "set_path", %{"path" => "derivation"})

    # Same browser session, no cookie round trip: this is what live navigation does.
    {:ok, chapter, _} = live(conn, "/learn/chapter/1")
    assert :sys.get_state(chapter.pid).socket.assigns.learning_path == "derivation"
  end
end
