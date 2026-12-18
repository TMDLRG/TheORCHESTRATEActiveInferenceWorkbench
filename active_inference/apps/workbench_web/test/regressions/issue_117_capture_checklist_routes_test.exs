defmodule WorkbenchWeb.Regressions.Issue117CaptureChecklistRoutesTest do
  @moduledoc """
  #117 leftover: the screenshot capture checklist (`scripts/capture_screenshots.md`, the
  authoritative list for the guide) named a session address with a stale slug, which
  redirected to the chapter page instead of showing the session. Every route it lists
  must answer 200 itself.
  """
  # Some listed pages (/labs, /world, /glass) read the Mnesia spec registry.
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest

  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 117

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()

    unless Process.whereis(WorldModels.Bus),
      do: start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    :ok
  end

  @checklist Path.expand("../../../../../scripts/capture_screenshots.md", __DIR__)

  test "every route in the capture checklist answers 200 without a redirect" do
    routes =
      for [_, route] <- Regex.scan(~r/^\| `(\/[^`]*)` \|/m, File.read!(@checklist)), do: route

    assert length(routes) >= 30

    failing =
      for route <- routes,
          status = get(build_conn(), route).status,
          status != 200,
          do: {route, status}

    assert failing == []
    assert "/learn/session/4/s1_setup" in routes
  end
end
