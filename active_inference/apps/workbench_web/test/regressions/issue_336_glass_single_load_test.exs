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

  # Glass shows a browser only its own agents (the Studio owner rule).
  @owner "owner-i336-glass-0123456789abcdef"

  defp owner_conn, do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => @owner})

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok = WorkbenchWeb.RunOwners.claim_agent("agent-336", @owner)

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
    static = owner_conn() |> get("/glass/agent/agent-336") |> html_response(200)
    refute static =~ "t.single.load"

    {:ok, _view, html} = live(owner_conn(), "/glass/agent/agent-336")
    assert html =~ "t.single.load"
  end

  test "landing page: the static render does not scan the log, the connected one does" do
    static = owner_conn() |> get("/glass") |> html_response(200)
    refute static =~ "agent-336"

    {:ok, _view, html} = live(owner_conn(), "/glass")
    assert html =~ "agent-336"
  end
end
