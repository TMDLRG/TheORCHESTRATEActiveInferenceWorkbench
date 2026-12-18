defmodule WorkbenchWeb.Regressions.Issue50FLabelsPagesTest do
  @moduledoc """
  #50 leftover: the engine scores policies with an F built from floored logarithms,
  which can sit far below -ln p(o); Plan also keeps the exact value (`last_f_exact`),
  but no page showed it, and "Min F" on Labs, Studio and Run Maze and the F list on
  Glass did not say F was floored.

  Every page that shows F now labels it "floored" and shows the exact value beside it
  when the agent state has one (`WorkbenchWeb.Components.FreeEnergy`).
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: 50
  @moduletag :capture_log

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorkbenchWeb.Components.FreeEnergy
  alias WorldModels.{Event, EventLog}

  @endpoint WorkbenchWeb.Endpoint

  @min_f_label "Min F <small>(floored)</small>"

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    # The browser that starts a run is its owner (issue #43): one session throughout.
    owner = "owner-50-#{System.unique_integer([:positive])}-abcdefghijkl"
    %{owner: owner, conn: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner})}
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # The text a page must show for the telemetry card's lowest F.
  defp expected_min_f(%{last_f: f, last_f_exact: exact}) do
    {min, i} = f |> Enum.with_index() |> Enum.min_by(&elem(&1, 0))
    {FreeEnergy.fmt(min), FreeEnergy.fmt(Enum.at(exact, i))}
  end

  defp assert_min_f(html, agent) do
    assert agent.last_f != [] and length(agent.last_f_exact) == length(agent.last_f)
    {floored, exact} = expected_min_f(agent)
    assert html =~ @min_f_label
    assert html =~ "</span> = #{floored}"
    assert html =~ "exact #{exact}"
  end

  describe "the shared component" do
    test "labels F floored and shows the exact value of the policy with the lowest F" do
      html = render_component(&FreeEnergy.min_f/1, f: [2.0, 1.0, 3.0], f_exact: [9.0, 4.5, 8.0])
      assert html =~ @min_f_label
      assert html =~ "= 1.000"
      assert html =~ "exact 4.500"
    end

    test "without exact values for this F (none kept, or of another tick) it shows none" do
      for f_exact <- [nil, [], [4.5]] do
        html = render_component(&FreeEnergy.min_f/1, f: [2.0, 1.0], f_exact: f_exact)
        assert html =~ @min_f_label
        refute html =~ "exact"
      end

      assert render_component(&FreeEnergy.min_f/1, f: [], f_exact: []) =~
               "#{@min_f_label}</span> = —"
    end
  end

  test "/world: Min F and the policy table say floored and show the exact F", %{conn: conn} do
    {:ok, v, html} = live(conn, "/world")
    refute html =~ "Min F ="

    render_click(v, "create_episode", %{})
    render_click(v, "step", %{})
    html = render_async(v, 30_000)

    agent = assigns(v).summary.agent
    assert_min_f(html, agent)

    # The policy table: a floored column and an exact column, for the most probable policy.
    assert html =~ "F <small>(floored)</small></th>"
    assert html =~ ">F exact</th>"
    {_p, top} = agent.policy_posterior |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
    assert html =~ FreeEnergy.fmt(Enum.at(agent.last_f_exact, top))
  end

  test "/labs: Min F says floored and shows the exact F", %{conn: conn} do
    {:ok, v, _} = live(conn, "/labs?recipe=pomdp-tiny-corridor")
    render_click(v, "create_episode", %{})
    render_click(v, "step", %{})
    html = render_async(v, 30_000)

    assert_min_f(html, assigns(v).summary.agent)
  end

  test "/studio run: Min F says floored and shows the exact F", %{conn: conn} do
    {:ok, v, _} = live(conn, "/studio/new")
    render_click(v, "set_flow", %{"flow" => "recipe"})
    render_change(v, "select_recipe", %{"recipe" => "pomdp-tiny-corridor"})
    render_click(v, "start_from_recipe", %{})
    {path, _} = assert_redirect(v)
    {:ok, v, _} = live(conn, path)

    render_click(v, "step", %{})
    html = render_async(v, 30_000)

    assert_min_f(html, assigns(v).summary.agent)
  end

  describe "/glass/agent/:id" do
    defp obs do
      ObservationPacket.new(%{
        t: 0,
        world_run_id: "r50",
        terminal?: false,
        blanket: Blanket.maze_default(),
        channels: %{
          wall_north: :wall,
          wall_south: :open,
          wall_east: :open,
          wall_west: :wall,
          goal_cue: :east,
          tile: :start,
          wall_hit: :clear
        }
      })
    end

    test "a live agent: last_f is labelled floored and last_f_exact is shown", %{
      conn: conn,
      owner: owner
    } do
      id = "agent-50-#{System.unique_integer([:positive])}"

      bundle =
        BundleBuilder.for_maze(
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: Blanket.maze_default(),
          horizon: 2,
          policy_depth: 2
        )

      {:ok, ^id, _} =
        Runtime.start_agent(%{agent_id: id, bundle: bundle, blanket: Blanket.maze_default()})

      on_exit(fn -> Runtime.stop_agent(id) end)
      {:ok, _} = Runtime.perceive(id, obs())
      {:ok, _} = Runtime.plan(id)
      {:ok, %{agent: %{state: state}}} = Runtime.state(id)

      # Glass shows a browser only its own agents.
      :ok = WorkbenchWeb.RunOwners.claim_agent(id, owner)
      {:ok, _v, html} = live(conn, "/glass/agent/#{id}")

      assert html =~ "last_f (first 5 — F vector, floored)"
      assert html =~ "last_f_exact (first 5 — F, exact)"
      assert html =~ :erlang.float_to_binary(hd(state.last_f_exact), decimals: 4)
    end

    test "rebuilt from the event log (no exact value is logged): labelled floored", %{
      conn: conn,
      owner: owner
    } do
      :ok =
        EventLog.append(
          Event.new(
            type: "agent.planned",
            ts_usec: 1_000,
            provenance: %{agent_id: "agent-50-log"},
            data: %{t: 0, f: [1.5, 2.5], g: [0.1, 0.2], chosen_action: :move_east}
          )
        )

      :ok = WorkbenchWeb.RunOwners.claim_agent("agent-50-log", owner)
      {:ok, _v, html} = live(conn, "/glass/agent/agent-50-log")
      assert html =~ "last_f (F vector, floored, first 5)"
      assert html =~ "1.5000"
      refute html =~ "last_f_exact"
    end
  end

  test "/labs/birdsong-call-response: the policy table has a floored and an exact F column",
       %{conn: conn} do
    {:ok, v, _} = live(conn, "/labs/birdsong-call-response")
    render_click(v, "load_demo", %{"motif" => "c"})
    html = render_click(v, "run", %{})

    assert html =~ "F <small>(floored)</small></th>"
    assert html =~ ">F exact</th>"

    %{agent: agent} = assigns(v).snapshot
    assert length(agent.last_f_exact) == length(agent.last_f)
    {_q, top} = agent.policy_posterior |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
    assert html =~ :erlang.float_to_binary(Enum.at(agent.last_f_exact, top), decimals: 4)
  end
end
