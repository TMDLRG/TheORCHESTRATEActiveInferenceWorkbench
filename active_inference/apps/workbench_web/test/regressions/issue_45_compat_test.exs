defmodule WorkbenchWeb.Regressions.Issue45CompatTest do
  @moduledoc "#45: attach compatibility compared only n_obs/n_states, so a bundle for one maze was accepted for another of the same size."
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [45]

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
end
