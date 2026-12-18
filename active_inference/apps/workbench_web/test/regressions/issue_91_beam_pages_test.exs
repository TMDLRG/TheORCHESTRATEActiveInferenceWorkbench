defmodule WorkbenchWeb.Regressions.Issue91BeamPagesTest do
  @moduledoc """
  #91 leftover, the beam planner: what ships is inside the beam budget, and a Builder
  beam over it is refused at its first step with the sentence that says what to lower,
  before any search (`AgentPlane.BundleBuilder.check_beam_work!/5`).
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: 91
  @moduletag :capture_log

  alias AgentPlane.Actions.SophisticatedPlan
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds.Examples
  alias WorldPlane.Worlds

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  # The planner's parameters as `SophisticatedPlan` receives them (schema defaults first).
  defp planner_params(opts) do
    Map.merge(
      %{horizon: 5, tree_policy: "exhaustive", beam_width: 8, discount: 0.95},
      opts[:planner_params] || %{}
    )
  end

  defp with_beam(spec, width, horizon) do
    nodes =
      Enum.map(spec.topology.nodes, fn
        %{type: "sophisticated_planner"} = n ->
          %{n | params: Map.merge(n.params, %{"beam_width" => width, "horizon" => horizon})}

        n ->
          n
      end)

    %{spec | topology: %{spec.topology | nodes: nodes}}
  end

  test "every example with a sophisticated planner fits, on every maze it compiles on" do
    checked =
      for id <- Examples.ids(),
          maze <- Worlds.all(),
          {:ok, bundle, opts} <- [SpecCompiler.compile(Examples.fetch(id), maze)],
          opts[:planner] == :sophisticated do
        assert :ok = SophisticatedPlan.check_work(bundle, planner_params(opts)),
               "#{id} on #{maze.id}"

        {id, maze.id}
      end

    # The L3 example (a beam) on every maze.
    assert length(checked) == length(Worlds.all())
  end

  test "every recipe with a sophisticated planner fits" do
    checked =
      for recipe <- Loader.list(),
          {:ok, %{spec: spec, world: world}} <- [RecipeSpec.from_recipe(recipe)],
          {:ok, bundle, opts} <- [SpecCompiler.compile(spec, Worlds.fetch(world))],
          opts[:planner] == :sophisticated do
        params = planner_params(opts)
        assert params.tree_policy == "beam"
        assert :ok = SophisticatedPlan.check_work(bundle, params), recipe["slug"]
        recipe["slug"]
      end

    assert "sophisticated-plan-tree-search" in checked
    assert "sophisticated-plan-prune" in checked
  end

  test "a Builder beam over the budget is a step error; the world does not move" do
    maze = Worlds.hierarchical_maze()

    spec =
      "example-l3-sophisticated-planner"
      |> Examples.fetch()
      |> with_beam(64, 20)

    {:ok, bundle, opts} = SpecCompiler.compile(spec, maze)
    assert opts[:planner_params].beam_width == 64

    {:ok, pid} =
      Episode.start_link(
        session_id: "i91-beam",
        maze: maze,
        blanket: Blanket.maze_default(),
        bundle: bundle,
        agent_id: "i91-beam",
        max_steps: 4,
        goal_idx: elem(maze.goal, 1) * maze.width + elem(maze.goal, 0),
        mode: :pure,
        planner_mode: :sophisticated,
        planner_params: opts[:planner_params]
      )

    assert {:error, {:action_failed, why}} = Episode.step(pid)
    assert why =~ "planning work for a beam of width 64 over horizon 20 on 121 states"
    assert why =~ "Lower beam_width to"
    assert Episode.inspect_state(pid).steps == 0
  end
end
