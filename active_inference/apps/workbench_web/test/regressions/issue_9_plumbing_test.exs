defmodule WorkbenchWeb.Regressions.Issue9PlumbingTest do
  @moduledoc "#9: the sophisticated_planner node's params must reach the running planner."
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [9]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  test "SpecCompiler hands the L3 beam node's params to the runtime" do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l3-sophisticated-planner")
    {:ok, _bundle, opts} = SpecCompiler.compile(spec, Worlds.tiny_open_goal())

    assert opts[:planner] == :sophisticated

    assert opts[:planner_params] == %{
             horizon: 10,
             tree_policy: "beam",
             beam_width: 8,
             discount: 0.95
           }
  end

  test "a non-sophisticated spec carries no planner params" do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
    {:ok, _bundle, opts} = SpecCompiler.compile(spec, Worlds.tiny_open_goal())
    assert opts[:planner_params] == %{}
  end

  defp start_episode(session, planner_params) do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()
    s = elem(world.start, 1) * world.width + elem(world.start, 0)
    g = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    walls =
      world.grid
      |> Enum.filter(fn {_, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * world.width + c end)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: s,
        goal_idx: g,
        walls: walls,
        blanket: blanket,
        horizon: 2,
        policy_depth: 2,
        action_selection: :argmax
      )

    {:ok, pid} =
      Episode.start_link(
        session_id: session,
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: session,
        max_steps: 4,
        goal_idx: g,
        mode: :pure,
        planner_mode: :sophisticated,
        planner_params: planner_params
      )

    pid
  end

  test "Episode runs the planner with the topology's horizon and beam" do
    # exhaustive horizon 1 => the four one-step policies
    pid = start_episode("i9-h1", %{horizon: 1, tree_policy: "exhaustive"})
    {:ok, _} = Episode.step(pid)
    assert length(Episode.inspect_state(pid).agent.last_g) == 4

    # beam horizon 3, width 5 => exactly 5 surviving policies
    pid2 = start_episode("i9-beam", %{horizon: 3, tree_policy: "beam", beam_width: 5})
    {:ok, _} = Episode.step(pid2)
    assert length(Episode.inspect_state(pid2).agent.last_g) == 5
  end
end
