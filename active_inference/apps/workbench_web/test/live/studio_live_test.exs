defmodule WorkbenchWeb.StudioLiveTest do
  @moduledoc "Mount smoke tests for the Studio routes (#75: StudioLive had 0% coverage)."
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: [75]
  @moduletag :capture_log

  @endpoint WorkbenchWeb.Endpoint

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  for {path, marker} <- [
        {"/studio", "Studio"},
        {"/studio/new", "Studio"},
        {"/studio/trash", "rash"}
      ] do
    test "#{path} mounts and renders" do
      {:ok, _view, html} = live(build_conn(), unquote(path))
      assert html =~ unquote(marker)
    end
  end

  test "an unknown agent page does not crash the router" do
    conn = get(build_conn(), "/studio/agents/no-such-agent")
    assert conn.status in [200, 302, 404]
  end

  test "an unknown run session redirects or renders instead of crashing" do
    result = live(build_conn(), "/studio/run/no-such-session")

    assert match?({:ok, _, _}, result) or match?({:error, {:live_redirect, _}}, result) or
             match?({:error, {:redirect, _}}, result)
  end
end
