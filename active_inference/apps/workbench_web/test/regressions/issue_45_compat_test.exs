defmodule WorkbenchWeb.Regressions.Issue45CompatTest do
  @moduledoc "#45: attach compatibility compared only n_obs/n_states, so a bundle for one maze was accepted for another of the same size."
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, RunOwners}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [45]

  @endpoint WorkbenchWeb.Endpoint

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp start_for(world) do
    blanket = Blanket.maze_default()

    walls =
      world.grid
      |> Enum.filter(fn {_, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * world.width + c end)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: 0,
        goal_idx: 1,
        walls: walls,
        blanket: blanket,
        horizon: 1,
        policy_depth: 1,
        spec_id: "spec-i45"
      )

    aid = "agent-i45-#{System.unique_integer([:positive])}"

    {:ok, _, _} =
      Runtime.start_tracked_agent(
        %{agent_id: aid, spec_id: "spec-i45", bundle: bundle, blanket: blanket, goal_idx: 1},
        source: :studio
      )

    on_exit(fn -> Runtime.stop_agent(aid) end)
    aid
  end

  test "same-size but structurally different mazes are refused" do
    aid = start_for(Worlds.forked_paths())
    assert :ok = Episode.check_compatibility(aid, :forked_paths)
    assert {:error, {:structure, _}} = Episode.check_compatibility(aid, :deceptive_dead_end)
  end

  test "a structure check that raises refuses the attach instead of passing it" do
    aid = start_for(Worlds.forked_paths())
    assert :ok = Episode.check_compatibility(aid, :forked_paths)

    # Give the running agent a likelihood the check cannot read (not a matrix),
    # keeping the maze's dimensions: the wall comparison raises. It used to be
    # rescued as :ok, so the attach went ahead unchecked.
    :sys.replace_state(Runtime.whereis(aid), fn st ->
      put_in(st.agent.state.bundle.a, [1.0, 2.0])
    end)

    assert {:error, {:structure, %{reason: :check_failed, world: :forked_paths, error: msg}}} =
             Episode.check_compatibility(aid, :forked_paths)

    assert msg =~ "Enumerable"

    assert {:error, {:structure, %{reason: :check_failed}}} =
             Episode.attach(agent_id: aid, world_id: :forked_paths, max_steps: 2)

    # Studio New says why, and keeps the attach button disabled.
    owner = "owner-i45-0123456789abcdef"
    :ok = RunOwners.claim_agent(aid, owner)
    conn = Plug.Test.init_test_session(build_conn(), %{"owner_id" => owner})
    {:ok, view, _html} = live(conn, "/studio/new?agent=#{aid}")
    html = render_change(view, "select_world", %{"world_id" => "forked_paths"})
    assert html =~ "Could not check that the agent was built for this maze"
    assert has_element?(view, "button[phx-click=start_attach][disabled]")
  end
end
