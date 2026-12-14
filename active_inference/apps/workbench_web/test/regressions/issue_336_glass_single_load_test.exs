defmodule WorkbenchWeb.Regressions.Issue336GlassSingleLoadTest do
  @moduledoc """
  #336 -- the Glass pages read the whole event log twice per visit (static render and
  connected LiveView). The log is now read once, by the connected LiveView.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: [336]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}

  @endpoint WorkbenchWeb.Endpoint

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    :ok =
      EventLog.append(
        Event.new(
          type: "t.single.load",
          ts_usec: 1_000,
          provenance: %{agent_id: "agent-336"},
          data: %{}
        )
      )

    :ok
  end

  test "agent page: the static render does not read the log, the connected one does" do
    static = build_conn() |> get("/glass/agent/agent-336") |> html_response(200)
    refute static =~ "t.single.load"

    {:ok, _view, html} = live(build_conn(), "/glass/agent/agent-336")
    assert html =~ "t.single.load"
  end

  test "landing page: the static render does not scan the log, the connected one does" do
    static = build_conn() |> get("/glass") |> html_response(200)
    refute static =~ "agent-336"

    {:ok, _view, html} = live(build_conn(), "/glass")
    assert html =~ "agent-336"
  end
end
