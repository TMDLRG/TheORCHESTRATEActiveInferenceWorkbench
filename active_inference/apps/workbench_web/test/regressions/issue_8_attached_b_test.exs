defmodule WorkbenchWeb.Regressions.Issue8AttachedBTest do
  @moduledoc """
  #8: B learning (DirichletUpdateB) must run for attached / supervised agents too, credited to
  the action that produced each transition. Fails if the attached path does not run the B
  learner (counts stay absent).
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.Runtime
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @moduletag issue: [8]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp attach(spec_id) do
    maze = Worlds.tiny_open_goal()
    {:ok, spec} = AgentRegistry.fetch_spec(spec_id)
    {:ok, bundle, _} = SpecCompiler.compile(spec, maze, blanket: Blanket.maze_default())
    aid = "agent-i23-#{System.unique_integer([:positive])}"

    {:ok, _, _} =
      Runtime.start_tracked_agent(
        %{
          agent_id: aid,
          spec_id: spec_id,
          bundle: bundle,
          blanket: Blanket.maze_default(),
          goal_idx: bundle.dims.n_states - 1
        },
        source: :studio
      )

    on_exit(fn -> Runtime.stop_agent(aid) end)
    opts = Episode.planner_opts(spec_id, maze)
    {:ok, pid, sid} = Episode.attach([agent_id: aid, world_id: maze.id, max_steps: 6] ++ opts)
    {aid, pid, sid, opts, bundle}
  end

  test "an attached L4 agent accumulates Dirichlet B counts for the actions it took" do
    {aid, pid, sid, _opts, bundle} = attach("example-l4-dirichlet-learner")
    refute Map.has_key?(bundle, :dirichlet_b_counts)

    for _ <- 1..4, do: Episode.step(sid)
    {:ok, srv} = Runtime.state(aid)
    live = srv.agent.state.bundle

    counts = Map.get(live, :dirichlet_b_counts, %{})
    assert map_size(counts) >= 1, "attached path never ran DirichletUpdateB"
    # counts are keyed by action atoms of the vocabulary
    assert Enum.all?(Map.keys(counts), &(&1 in bundle.actions))
    Episode.stop_attached(pid)
  end
end
