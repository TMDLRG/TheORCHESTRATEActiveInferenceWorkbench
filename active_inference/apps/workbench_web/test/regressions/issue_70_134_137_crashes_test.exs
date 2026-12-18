defmodule WorkbenchWeb.Regressions.Issue70And134And137Test do
  @moduledoc """
  #70  Glass signal card raised KeyError on events whose provenance lacks
       equation_id/spec_id/agent_id (runtime.*, spec.saved).
  #134 tutorial `goto` with a non-integer step exited the LiveView.
  #137 cookbook `filter_level` with a non-integer exited the LiveView.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [70, 134, 137]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  test "#70 span card renders for an event with a minimal provenance" do
    # Glass shows a signal only to the owner of its agent (the Studio owner rule).
    owner = "owner-i70-span-0123456789abcdef"
    :ok = WorkbenchWeb.RunOwners.claim_agent("agent-i70-min", owner)
    conn = fn -> Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner}) end

    # An agent id and nothing else: no equation, spec or family to resolve.
    event =
      Event.new(%{
        type: "runtime.agent_started",
        provenance: %{agent_id: "agent-i70-min"},
        data: %{}
      })

    # No agent id either: owned by nobody, so not shown -- but still no crash.
    bare =
      Event.new(%{
        type: "runtime.agent_started",
        provenance: %{trace_id: "t", span_id: "s"},
        data: %{}
      })

    :ok = EventLog.append(event)
    :ok = EventLog.append(bare)
    EventLog.Writer.flush()

    {:ok, _view, html} = live(conn.(), "/glass/signal/#{event.id}")
    assert html =~ "runtime.agent_started"
    assert html =~ "No equation_id on this event"
    assert html =~ "No spec on this event"

    {:ok, _view, html} = live(conn.(), "/glass/signal/#{bare.id}")
    assert html =~ "Signal not found"
    refute html =~ "open agent"
  end

  test "#134 tutorial ignores a malformed step" do
    {:ok, v, _} = live(build_conn(), "/guide/build-your-first")
    _ = render_hook(v, "goto", %{"step" => "abc"})
    _ = render_hook(v, "goto", %{"step" => "3"})
    assert Process.alive?(v.pid)
  end

  test "#137 cookbook ignores a malformed level filter" do
    {:ok, v, _} = live(build_conn(), "/cookbook")
    _ = render_hook(v, "filter_level", %{"level" => "abc"})
    _ = render_hook(v, "nonsense", %{})
    assert Process.alive?(v.pid)
  end
end
