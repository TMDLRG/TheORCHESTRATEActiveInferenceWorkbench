defmodule WorkbenchWeb.Regressions.GlassOwnershipTest do
  @moduledoc """
  Glass (`/glass`, `/glass/agent/:id`, `/glass/signal/:id`) listed and showed every
  agent on the server to every browser, although Studio scopes agents to the
  browser that started them (#43, #86, #145). Glass now follows the Studio rule:
  a browser sees only the agents claimed for its `owner_id` in
  `WorkbenchWeb.RunOwners`; a foreign agent, and a logged agent with no recorded
  owner, is "not found" for everyone else, with nothing of it shown.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.RunOwners
  alias WorldModels.{AgentRegistry, Event, EventLog, EventLog.Setup, Seeds, Spec}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag :capture_log

  @owner_a "owner-glass-a-0123456789abcdef"
  @owner_b "owner-glass-b-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    n = System.unique_integer([:positive])
    ids = %{a: "agent-gla-#{n}", b: "agent-glb-#{n}", nobody: "agent-glx-#{n}"}

    for {who, aid} <- ids do
      log(aid, "glass.secret.#{who}", %{secret: "payload-#{who}-#{n}"})
    end

    :ok = RunOwners.claim_agent(ids.a, @owner_a)
    :ok = RunOwners.claim_agent(ids.b, @owner_b)
    %{ids: ids}
  end

  defp conn_for(owner), do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner})

  defp log(agent_id, type, data, provenance \\ %{}) do
    event =
      Event.new(%{
        type: type,
        provenance: Map.merge(%{agent_id: agent_id, spec_id: "spec-gl-#{agent_id}"}, provenance),
        data: data
      })

    :ok = EventLog.append(event)
    _ = EventLog.Writer.flush()
    event
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # Claims older than the 24 h grace are what the sweep looks at; write one
  # straight into the cache with an old timestamp.
  defp old_claim(aid, owner), do: :ets.insert(RunOwners, {{:agent, aid}, owner, 0})

  describe "/glass" do
    test "each browser lists only its own agents", %{ids: ids} do
      {:ok, _v, html_a} = live(conn_for(@owner_a), "/glass")
      assert html_a =~ ids.a
      refute html_a =~ ids.b
      refute html_a =~ ids.nobody

      {:ok, _v, html_b} = live(conn_for(@owner_b), "/glass")
      assert html_b =~ ids.b
      refute html_b =~ ids.a
      refute html_b =~ ids.nobody

      # A brand-new browser (no session yet) sees no one's agents.
      {:ok, _v, html_new} = live(build_conn(), "/glass")
      for aid <- Map.values(ids), do: refute(html_new =~ aid)
      assert html_new =~ "Historic agents (0)"
    end

    test "the live list is scoped too, and the page states the rule", %{ids: ids} do
      {:ok, _} =
        AgentRegistry.register_spec(
          Spec.new(%{
            id: "spec-gl-live",
            archetype_id: "pomdp_maze",
            family_id: "F",
            primary_equation_ids: [],
            bundle_params: %{}
          })
        )

      live_a = ids.a <> "-live"
      :ok = AgentRegistry.attach_live(live_a, "spec-gl-live")
      :ok = RunOwners.claim_agent(live_a, @owner_a)

      {:ok, view_a, html_a} = live(conn_for(@owner_a), "/glass")
      assert html_a =~ "Live agents (1)"
      assert Enum.map(assigns(view_a).live_agents, &elem(&1, 0)) == [live_a]

      {:ok, view_b, html_b} = live(conn_for(@owner_b), "/glass")
      assert html_b =~ "Live agents (0)"
      refute html_b =~ live_a
      assert assigns(view_b).live_agents == []

      assert html_b =~ ~s(id="glass-owner-rule")
      assert html_b =~ "no recorded owner"
    end

    test "bus events of another browser's agent never reach the list", %{ids: ids} do
      {:ok, view, _} = live(conn_for(@owner_b), "/glass")
      log(ids.a, "glass.later", %{})
      log(ids.nobody, "glass.later", %{})
      :sys.get_state(view.pid)
      send(view.pid, :flush)
      html = render(view)
      refute html =~ ids.a
      refute html =~ ids.nobody
      assert html =~ ids.b
    end
  end

  describe "/glass/agent/:id" do
    test "a foreign agent is refused like a missing one, without its data", %{ids: ids} do
      {:ok, view, html} = live(conn_for(@owner_b), "/glass/agent/#{ids.a}")
      assert html =~ "Agent not found"
      refute html =~ "glass.secret.a"
      refute html =~ "payload-a"
      refute html =~ "spec-gl-#{ids.a}"
      refute Map.has_key?(assigns(view), :history)

      # Its bus topic was not joined, and events or hooks change nothing.
      send(view.pid, {:world_event, log(ids.a, "glass.secret.later", %{})})
      send(view.pid, :flush)

      for {ev, params} <- [
            {"scrub", %{"ts" => "99999999999999999"}},
            {"filter_type", %{"type" => "glass.secret.a"}},
            {"filter_equation", %{"equation_id" => "x"}}
          ] do
        assert render_hook(view, ev, params) =~ "Agent not found"
      end

      html = render(view)
      refute html =~ "glass.secret"
      refute html =~ "payload-a"

      # The same refusal as an id that does not exist.
      {:ok, _v, missing} = live(conn_for(@owner_b), "/glass/agent/agent-gl-does-not-exist")
      assert missing =~ "Agent not found"

      # And on the plain HTTP render.
      static = conn_for(@owner_b) |> get("/glass/agent/#{ids.a}") |> html_response(200)
      assert static =~ "Agent not found"
      refute static =~ "spec-gl-#{ids.a}"
    end

    test "the owner still sees the full trace", %{ids: ids} do
      {:ok, view, html} = live(conn_for(@owner_a), "/glass/agent/#{ids.a}")
      refute html =~ "Agent not found"
      assert html =~ "glass.secret.a"
      assert html =~ "of 1 recorded"
      assert assigns(view).history.count == 1

      log(ids.a, "glass.secret.again", %{})
      :sys.get_state(view.pid)
      send(view.pid, :flush)
      assert render(view) =~ "of 2 recorded"
    end

    test "a logged agent with no recorded owner is shown to nobody", %{ids: ids} do
      for owner <- [@owner_a, @owner_b] do
        {:ok, _v, html} = live(conn_for(owner), "/glass/agent/#{ids.nobody}")
        assert html =~ "Agent not found"
        refute html =~ "payload-nobody"
      end

      {:ok, _v, html} = live(build_conn(), "/glass/agent/#{ids.nobody}")
      assert html =~ "Agent not found"
    end
  end

  describe "/glass/signal/:id" do
    test "a signal opens only for the owner of its agent", %{ids: ids} do
      [own] = EventLog.query(agent_id: ids.a)

      {:ok, _v, html} = live(conn_for(@owner_a), "/glass/signal/#{own.id}")
      assert html =~ "glass.secret.a"
      assert html =~ "payload-a"

      {:ok, _v, html} = live(conn_for(@owner_b), "/glass/signal/#{own.id}")
      assert html =~ "Signal not found"
      refute html =~ "glass.secret.a"
      refute html =~ "payload-a"

      [unowned] = EventLog.query(agent_id: ids.nobody)

      for owner <- [@owner_a, @owner_b] do
        {:ok, _v, html} = live(conn_for(owner), "/glass/signal/#{unowned.id}")
        assert html =~ "Signal not found"
        refute html =~ "payload-nobody"
      end
    end

    test "an event that names no agent is owned by nobody" do
      event =
        Event.new(%{
          type: "runtime.glass.orphan",
          provenance: %{trace_id: "t"},
          data: %{k: "orphan-data"}
        })

      :ok = EventLog.append(event)
      _ = EventLog.Writer.flush()

      {:ok, _v, html} = live(conn_for(@owner_a), "/glass/signal/#{event.id}")
      assert html =~ "Signal not found"
      refute html =~ "orphan-data"
    end
  end

  describe "agents started from the pages are claimed for their browser" do
    setup do
      :ok = Seeds.Examples.seed_all!()
      :ok
    end

    test "Labs: the creator's Glass lists the agent, another browser's does not" do
      {:ok, view, _} = live(conn_for(@owner_a), "/labs")
      _ = render_hook(view, "create_episode", %{})
      %{agent_id: aid, episode_pid: pid} = assigns(view)
      assert is_binary(aid)
      on_exit(fn -> if Process.alive?(pid), do: Process.exit(pid, :kill) end)

      assert RunOwners.agent_owner?(aid, @owner_a)
      refute RunOwners.agent_owner?(aid, @owner_b)

      {:ok, _v, html_a} = live(conn_for(@owner_a), "/glass")
      assert html_a =~ aid

      {:ok, _v, html_b} = live(conn_for(@owner_b), "/glass")
      refute html_b =~ aid

      {:ok, _v, html_b} = live(conn_for(@owner_b), "/glass/agent/#{aid}")
      assert html_b =~ "Agent not found"

      _ = render_hook(view, "stop", %{})
    end

    test "World: the created agent belongs to its browser" do
      {:ok, view, _} = live(conn_for(@owner_a), "/world")
      view |> element("button", "Create agent + world") |> render_click()
      aid = assigns(view).agent_id
      assert is_binary(aid)

      assert RunOwners.agent_owner?(aid, @owner_a)
      refute RunOwners.agent_owner?(aid, @owner_b)
    end

    test "Meadow: every placed bird belongs to its browser" do
      {:ok, view, _} = live(conn_for(@owner_a), "/labs/meadow")
      render_click(view, "select_tier", %{"tier" => "simple"})
      render_click(view, "place_bird", %{"col" => "0", "row" => "0"})
      render_click(view, "start", %{})
      render_click(view, "pause", %{})
      birds = Enum.map(assigns(view).placed, & &1.agent_id)
      assert [_] = birds

      for aid <- birds do
        assert RunOwners.agent_owner?(aid, @owner_a)
        refute RunOwners.agent_owner?(aid, @owner_b)
      end

      render_click(view, "stop", %{})
    end
  end

  describe "RunOwners.sweep/0" do
    test "keeps an agent claim while the log holds the agent's trace", %{ids: ids} do
      traceless = "agent-gl-gone-#{System.unique_integer([:positive])}"
      old_claim(ids.a, @owner_a)
      old_claim(traceless, @owner_a)

      assert :ok = RunOwners.sweep()
      assert RunOwners.agent_owner?(ids.a, @owner_a)
      refute RunOwners.agent_owner?(traceless, @owner_a)
    end
  end
end
