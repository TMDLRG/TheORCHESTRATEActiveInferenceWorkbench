defmodule WorkbenchWeb.Regressions.Issue70And185Test do
  @moduledoc """
  #70  Glass hid historic agents behind a busy one, re-read and kept the whole
       log on every event, and crashed on an agent too busy to answer.
  #185 every scrub replayed history twice; the landing page reloaded the whole
       specs table per event.

  Glass shows a browser only its own agents (the Studio owner rule): `append/1`
  claims every agent it logs for `@owner`, and the pages are opened as `@owner`.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.GlassLive.History
  alias WorkbenchWeb.RunOwners
  alias WorldModels.{AgentRegistry, Event, EventLog, EventLog.Setup, Spec}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [70, 185]

  @owner "owner-i70-glass-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp event(agent_id, i, attrs \\ %{}) do
    Event.new(
      Map.merge(
        %{
          type: "agent.planned",
          provenance: %{agent_id: agent_id, spec_id: "spec-g", equation_id: "eq_x"},
          data: %{chosen_action: :move_north, best_policy_index: i, f: [i * 1.0]}
        },
        attrs
      )
    )
  end

  defp append(events) do
    for %{provenance: %{agent_id: aid}} when is_binary(aid) <- events,
        do: :ok = RunOwners.claim_agent(aid, @owner)

    Enum.each(events, &EventLog.append/1)
  end

  defp owner_conn, do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => @owner})
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # Let the page process everything in its mailbox, then its flush.
  defp settle(view) do
    :sys.get_state(view.pid)
    send(view.pid, :flush)
    render(view)
  end

  defp spec(id) do
    Spec.new(%{
      id: id,
      archetype_id: "pomdp_maze",
      family_id: "F",
      primary_equation_ids: [],
      bundle_params: %{id: id}
    })
  end

  describe "landing page" do
    test "an agent stays listed however busy a newer one is" do
      append([event("agent-old", 0)])
      append(for i <- 1..600, do: event("agent-busy", i))

      {:ok, _view, html} = live(owner_conn(), "/glass")
      assert html =~ "agent-old"
      assert html =~ "Historic agents (2)"
    end

    test "new events update the lists without touching the log or the specs table" do
      {:ok, _} = AgentRegistry.register_spec(spec("spec-one"))
      {:ok, view, _} = live(owner_conn(), "/glass")

      # A spec written behind the page's back shows that plain events do not
      # reload the table, and that spec.saved does.
      {:ok, _} = AgentRegistry.register_spec(spec("spec-two"))
      append([event("agent-new", 1)])
      html = settle(view)
      assert html =~ "agent-new"
      refute html =~ "spec-two"

      append([event(nil, 1, %{type: "spec.saved", provenance: %{spec_id: "spec-two"}})])
      assert settle(view) =~ "spec-two"
    end

    test "long lists are paged" do
      for i <- 1..60, do: {:ok, _} = AgentRegistry.register_spec(spec("spec-p#{i}"))
      append(for i <- 1..60, do: event("agent-p#{i}", i))
      {:ok, view, html} = live(owner_conn(), "/glass")
      assert html =~ "Registered specs (60)"
      assert length(assigns(view).specs) == 50
      assert length(assigns(view).historic_agents) == 50

      render_click(view, "more_specs", %{})
      render_click(view, "more_historic", %{})
      assert length(assigns(view).specs) == 60
      assert length(assigns(view).historic_agents) == 60
    end
  end

  describe "agent page" do
    test "keeps a bounded number of events but exact totals" do
      append(for i <- 1..700, do: event("agent-g", i))
      {:ok, view, html} = live(owner_conn(), "/glass/agent/agent-g")
      assert html =~ "of 700 recorded"

      h = assigns(view).history
      assert length(h.recent) == History.recent_max()
      assert h.count == 700
      refute Map.has_key?(assigns(view), :all_events)

      append([event("agent-g", 701)])
      assert settle(view) =~ "of 701 recorded"
      assert hd(assigns(view).visible_events).data.best_policy_index == 701
      assert assigns(view).history.state.best_policy_index == 701
    end

    test "an event seen at mount and again on the bus counts once" do
      e = event("agent-d", 1)
      append([e])
      {:ok, view, _} = live(owner_conn(), "/glass/agent/agent-d")
      send(view.pid, {:world_event, e})
      assert settle(view) =~ "of 1 recorded"
    end

    test "a filter finds old events that are no longer in memory" do
      append([event("agent-f", 0, %{type: "agent.perceived", data: %{t: 0}})])
      append(for i <- 1..600, do: event("agent-f", i))
      {:ok, view, _} = live(owner_conn(), "/glass/agent/agent-f")

      render_hook(view, "filter_type", %{"type" => "agent.perceived"})
      assert [%{type: "agent.perceived"}] = assigns(view).visible_events

      append([event("agent-f", 601)])
      settle(view)
      assert [%{type: "agent.perceived"}] = assigns(view).visible_events
    end

    test "scrubbing shows the state at that moment and new events leave it alone" do
      events = for i <- 1..20, do: event("agent-s", i)
      append(events)
      {:ok, view, _} = live(owner_conn(), "/glass/agent/agent-s")

      # Events created within one clock tick share a timestamp.
      ts = Enum.at(events, 4).ts_usec
      html = render_hook(view, "scrub", %{"ts" => to_string(ts)})
      assert html =~ "[scrubbed]"
      scrubbed = assigns(view).scrub_state
      assert scrubbed.count == Enum.count(events, &(&1.ts_usec <= ts))

      assert scrubbed.state.best_policy_index in for(
               e <- events,
               e.ts_usec == ts,
               do: e.data.best_policy_index
             )

      append([event("agent-s", 99)])
      settle(view)
      assert assigns(view).scrub_state == scrubbed
      refute render_hook(view, "scrub_reset", %{}) =~ "[scrubbed]"
    end

    test "a live agent that does not answer cannot stall or crash the page" do
      blanket = Blanket.maze_default()

      bundle =
        BundleBuilder.for_maze(
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          blanket: blanket,
          horizon: 1,
          policy_depth: 1
        )

      {:ok, _, pid} =
        Runtime.start_agent(%{agent_id: "agent-busy-g", bundle: bundle, blanket: blanket})

      on_exit(fn -> Runtime.stop_agent("agent-busy-g") end)
      append([event("agent-busy-g", 3)])
      :sys.suspend(pid)

      {us, {:ok, view, html}} =
        :timer.tc(fn -> live(owner_conn(), "/glass/agent/agent-busy-g") end)

      assert us < 4_000_000
      assert html =~ "[reconstructed]"

      :sys.resume(pid)
      append([event("agent-busy-g", 4)])
      settle(view)
      assert render_async(view, 6_000) =~ "[live]"
    end
  end
end
