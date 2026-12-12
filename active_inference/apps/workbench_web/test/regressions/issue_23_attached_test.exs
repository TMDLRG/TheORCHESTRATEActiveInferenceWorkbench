defmodule WorkbenchWeb.Regressions.Issue23AttachedTest do
  @moduledoc """
  #23: attached/supervised Episodes never ran the spec's Dirichlet learners and
  `reset` claimed success without resetting the live agent.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.Runtime
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @moduletag issue: [23]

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

  test "Dirichlet learners run for an attached L4 spec" do
    {aid, pid, sid, opts, bundle} = attach("example-l4-dirichlet-learner")
    assert opts[:extra_actions] != []

    assert {:ok, _} = Episode.step(sid)
    {:ok, srv} = Runtime.state(aid)
    refute srv.agent.state.bundle == bundle, "learner did not update the live bundle"
    Episode.stop_attached(pid)
  end

  test "reset on an attached episode is honest about the agent" do
    {_aid, pid, sid, _opts, _} = attach("example-l1-hello-pomdp")
    assert {:ok, _} = Episode.step(sid)
    assert {:error, :agent_beliefs_kept} = Episode.reset(sid)
    assert Episode.inspect_state(sid).steps == 0
    Episode.stop_attached(pid)
  end
end
