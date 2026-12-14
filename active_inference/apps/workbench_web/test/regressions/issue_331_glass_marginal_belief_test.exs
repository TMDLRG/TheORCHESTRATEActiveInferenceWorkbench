defmodule WorkbenchWeb.Regressions.Issue331GlassMarginalBeliefTest do
  @moduledoc """
  #331 -- the event log carries `marginal_state_belief` (#186) and the fold keeps it,
  but the scrub / reconstructed panel still printed "not recorded in the event log".
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: [331]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}

  @endpoint WorkbenchWeb.Endpoint

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    for {type, ts, data} <- [
          {"agent.perceived", 1_000, %{t: 0, marginal_state_belief: [0.2, 0.3, 0.5]}},
          {"agent.planned", 2_000, %{t: 0, chosen_action: :move_east}}
        ] do
      :ok =
        EventLog.append(
          Event.new(type: type, ts_usec: ts, provenance: %{agent_id: "agent-331"}, data: data)
        )
    end

    :ok
  end

  defp state_tree(html) do
    [_, tree] = String.split(html, "Agent state tree", parts: 2)
    tree |> String.split("</dl>", parts: 2) |> hd()
  end

  test "the reconstructed and scrubbed panels show the recorded belief values" do
    {:ok, view, html} = live(build_conn(), "/glass/agent/agent-331")

    for panel <- [state_tree(html), state_tree(render_hook(view, "scrub", %{"ts" => "1500"}))] do
      assert panel =~ "0.2", panel
      assert panel =~ "0.3", panel
      assert panel =~ "0.5", panel
      refute panel =~ "not recorded in the event log"
    end
  end

  test "a log without beliefs still says so instead of showing an empty vector" do
    :ok =
      EventLog.append(
        Event.new(
          type: "agent.planned",
          ts_usec: 3_000,
          provenance: %{agent_id: "agent-331-none"},
          data: %{t: 0, chosen_action: :move_east}
        )
      )

    {:ok, _view, html} = live(build_conn(), "/glass/agent/agent-331-none")
    assert state_tree(html) =~ "not recorded in the event log"
  end
end
