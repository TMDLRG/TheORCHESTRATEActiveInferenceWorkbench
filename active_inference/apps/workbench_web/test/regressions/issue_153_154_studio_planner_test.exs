defmodule WorkbenchWeb.Regressions.Issue153And154Test do
  @moduledoc """
  #153 Studio/attached episodes always sent the naive `plan` signal, so an L3
       (sophisticated) spec silently ran the naive planner.
  #154 the policy list / best index the UI shows must be the one the planner
       actually used (SophisticatedPlan re-enumerates policies).
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.Runtime
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, EventLog.Setup, Seeds}
  alias WorldPlane.Worlds

  @moduletag issue: [153, 154]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp start_for(spec_id) do
    maze = Worlds.tiny_open_goal()
    {:ok, spec} = AgentRegistry.fetch_spec(spec_id)
    {:ok, bundle, _opts} = SpecCompiler.compile(spec, maze, blanket: Blanket.maze_default())
    aid = "agent-i153-#{System.unique_integer([:positive])}"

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
    {aid, maze, bundle}
  end

  defp last_policies(aid) do
    {:ok, srv} = Runtime.state(aid)
    srv.agent.state.last_policies
  end

  test "an L3 spec attached through Studio runs SophisticatedPlan" do
    spec_id = "example-l3-sophisticated-planner"
    {aid, maze, _bundle} = start_for(spec_id)

    opts = Episode.planner_opts(spec_id, maze)
    assert opts[:planner_mode] == :sophisticated

    {:ok, pid, sid} =
      Episode.attach([agent_id: aid, world_id: maze.id, max_steps: 4] ++ opts)

    assert {:ok, _} = Episode.step(sid)

    assert is_list(last_policies(aid)),
           "SophisticatedPlan did not run (no re-enumerated policies)"

    # #154: the summary shows the policy list the posterior belongs to.
    summary = Episode.inspect_state(sid)
    assert length(summary.agent.policies) == length(summary.agent.policy_posterior)
    Episode.stop_attached(pid)
  end

  test "an L1 spec keeps the naive planner" do
    spec_id = "example-l1-hello-pomdp"
    {aid, maze, _} = start_for(spec_id)
    opts = Episode.planner_opts(spec_id, maze)
    refute opts[:planner_mode] == :sophisticated

    {:ok, pid, sid} = Episode.attach([agent_id: aid, world_id: maze.id, max_steps: 4] ++ opts)
    assert {:ok, _} = Episode.step(sid)
    assert last_policies(aid) == nil
    Episode.stop_attached(pid)
  end
end
