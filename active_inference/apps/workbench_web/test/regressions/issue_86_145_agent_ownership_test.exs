defmodule WorkbenchWeb.Regressions.Issue86And145Test do
  @moduledoc """
  #86: `/studio`, `/studio/agents/:id` and `/studio/trash` ignored the #43
  owner scoping, so any browser could list, stop, archive, trash, restore and
  permanently delete another browser's agents.

  #145: `/studio/new?agent=<foreign id>` let a foreign browser attach a run to
  someone else's agent and then stop/archive/trash it from the run page.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Instances, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, RunOwners}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [86, 145]

  @owner_a "owner-a-0123456789abcdef"
  @owner_b "owner-b-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    aid = "agent-i86-#{System.unique_integer([:positive])}"
    {:ok, _inst, _pid} = start_agent(aid)
    :ok = RunOwners.claim_agent(aid, @owner_a)
    on_exit(fn -> Runtime.stop_agent(aid) end)
    %{aid: aid}
  end

  defp conn_for(owner),
    do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner})

  defp state(aid), do: Instances.get(aid) |> elem(1) |> Map.fetch!(:state)

  test "/studio lists only the viewer's own agents", %{aid: aid} do
    {:ok, _view, html_a} = live(conn_for(@owner_a), "/studio")
    assert html_a =~ aid

    {:ok, _view, html_b} = live(conn_for(@owner_b), "/studio")
    refute html_b =~ aid
  end

  test "a foreign browser cannot see or drive another's agent panel", %{aid: aid} do
    {:ok, view, html} = live(conn_for(@owner_b), "/studio/agents/#{aid}")
    assert html =~ "Agent not found"

    for ev <- ["stop", "archive", "trash", "restore", "restart"] do
      _ = render_hook(view, ev, %{})
    end

    assert state(aid) == :live, "foreign socket changed another browser's agent"
  end

  test "the owner can still use the agent panel", %{aid: aid} do
    {:ok, view, html} = live(conn_for(@owner_a), "/studio/agents/#{aid}")
    refute html =~ "Agent not found"
    _ = render_hook(view, "trash", %{})
    assert state(aid) == :trashed
  end

  test "trash page: foreign browser cannot restore, delete or empty", %{aid: aid} do
    {:ok, _} = Runtime.trash(aid)

    {:ok, view, html} = live(conn_for(@owner_b), "/studio/trash")
    refute html =~ aid

    _ = render_hook(view, "restore", %{"agent_id" => aid})
    assert state(aid) == :trashed

    _ = render_hook(view, "confirm_delete", %{"agent_id" => aid})
    _ = render_hook(view, "delete", %{"agent_id" => aid})
    assert {:ok, _} = Instances.get(aid), "foreign socket purged another browser's agent"

    _ = render_hook(view, "confirm_empty", %{})
    _ = render_hook(view, "empty_trash", %{})
    assert {:ok, _} = Instances.get(aid), "foreign empty_trash deleted another's agent"

    # The owner's trash page does work.
    {:ok, view_a, html_a} = live(conn_for(@owner_a), "/studio/trash")
    assert html_a =~ aid
    _ = render_hook(view_a, "confirm_empty", %{})
    _ = render_hook(view_a, "empty_trash", %{})
    assert Instances.get(aid) == :error
  end

  test "#145: a foreign browser cannot attach a run to another's agent", %{aid: aid} do
    {:ok, view, html} = live(conn_for(@owner_b), "/studio/new?agent=#{aid}")
    refute html =~ aid, "agent picker leaked a foreign agent id"

    _ = render_hook(view, "select_agent", %{"agent_id" => aid})
    _ = render_hook(view, "select_world", %{"world_id" => "tiny_open_goal"})
    _ = render_hook(view, "start_attach", %{})

    assert RunOwners.session_ids_for(@owner_b) == []
    assert state(aid) == :live
  end

  test "Run page lifecycle needs the agent's owner, not just the session's", %{aid: aid} do
    sid = "sess-i145-#{System.unique_integer([:positive])}"

    {:ok, _pid, ^sid} =
      Episode.attach(agent_id: aid, world_id: :tiny_open_goal, max_steps: 4, session_id: sid)

    # B is (wrongly) recorded as the session owner but does not own the agent.
    :ok = RunOwners.claim(sid, @owner_b)
    on_exit(fn -> RunOwners.release(sid) end)
    {:ok, view, _} = live(conn_for(@owner_b), "/studio/run/#{sid}")

    for ev <- ["stop_episode", "archive", "trash"], do: render_hook(view, ev, %{})
    assert state(aid) == :live
  end

  defp start_agent(aid) do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    walls =
      world.grid
      |> Enum.filter(fn {_, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * world.width + c end)

    start_idx = elem(world.start, 1) * world.width + elem(world.start, 0)
    goal_idx = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: start_idx,
        goal_idx: goal_idx,
        walls: walls,
        blanket: blanket,
        horizon: 2,
        policy_depth: 2,
        spec_id: "spec-i86"
      )

    Runtime.start_tracked_agent(
      %{agent_id: aid, spec_id: "spec-i86", bundle: bundle, blanket: blanket, goal_idx: goal_idx},
      source: :studio,
      name: aid
    )
  end
end
