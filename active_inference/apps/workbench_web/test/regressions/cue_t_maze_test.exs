defmodule WorkbenchWeb.Regressions.CueTMazeTest do
  @moduledoc """
  The `epistemic-cue-before-reward` lab: an agent that does not know which arm of a T pays
  takes a detour to read the cue, and stops doing so when its preference is strong or it
  takes the cue to be worthless. The recipe quotes these measurements.
  """
  use WorldModels.MnesiaCase, async: false

  alias SharedContracts.Blanket
  alias WorkbenchWeb.Components.MazeView
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.{Maze, Worlds}

  @moduletag timeout: 600_000

  @slug "epistemic-cue-before-reward"
  @seeds 0..11

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp compile(overrides, maze) do
    recipe = Map.update!(Loader.get(@slug), "runtime", &Map.merge(&1, overrides))
    {:ok, %{spec: spec}} = RecipeSpec.from_recipe(recipe)
    {:ok, bundle, opts} = SpecCompiler.compile(spec, maze, blanket: Blanket.maze_default())
    {bundle, SpecCompiler.episode_opts(opts)}
  end

  defp episode(overrides, seed) do
    # The paying side alternates, so an agent that ignores the cue cannot be right by habit.
    maze = Worlds.cue_t_maze(if rem(seed, 2) == 0, do: :left, else: :right)
    {bundle, opts} = compile(overrides, maze)
    id = "cue-t-#{System.unique_integer([:positive])}"

    {:ok, pid} =
      Episode.start_link(
        [
          session_id: id,
          maze: maze,
          blanket: Blanket.maze_default(),
          bundle: Map.put(bundle, :rng_seed, seed),
          agent_id: id,
          goal_idx: SpecCompiler.goal_idx(maze),
          max_steps: 12
        ] ++ opts
      )

    summary = run(pid)
    Episode.stop(pid)

    %{
      read_cue?: Enum.any?(summary.world.history, &(&1.pos_after == maze.cue_tile)),
      goal?: summary.goal_reached?,
      steps: summary.steps
    }
  end

  defp run(pid) do
    case Episode.step(pid) do
      {:ok, _} -> run(pid)
      {:done, summary} -> summary
    end
  end

  defp measure(overrides) do
    results =
      @seeds
      |> Task.async_stream(&episode(overrides, &1), max_concurrency: 4, timeout: 300_000)
      |> Enum.map(fn {:ok, result} -> result end)

    %{
      read_cue: Enum.count(results, & &1.read_cue?),
      goal: Enum.count(results, & &1.goal?),
      steps: results |> Enum.map(& &1.steps) |> Enum.uniq()
    }
  end

  describe "the detour, over 12 seeds" do
    test "as the recipe ships it: reads the cue, then takes the paying arm" do
      assert measure(%{}) == %{read_cue: 12, goal: 12, steps: [4]}
    end

    test "with a strong preference: goes straight to an arm" do
      assert measure(%{"preference_strength" => 16.0}) == %{read_cue: 0, goal: 5, steps: [2]}
    end

    test "with a cue taken to be worthless: goes straight to an arm" do
      assert measure(%{"cue_reliability" => 0.21}) == %{read_cue: 0, goal: 9, steps: [2]}
    end
  end

  describe "the world" do
    test "shows the paying side on the cue tile only" do
      for {side, cue} <- [left: :west, right: :east] do
        maze = Worlds.cue_t_maze(side)
        assert Maze.cue_at(maze, maze.cue_tile) == cue
        assert Maze.cue_at(maze, maze.start) == nil
      end

      blank = Worlds.cue_t_maze(:left, cue_shown: false)
      assert Maze.cue_at(blank, blank.cue_tile) == :unknown
    end

    test "ends the episode on either arm, with the goal on one only" do
      maze = Worlds.cue_t_maze()
      [decoy] = maze.decoys
      assert Maze.terminal?(maze, decoy) and not Maze.goal?(maze, decoy)
      assert Maze.terminal?(maze, maze.goal) and Maze.goal?(maze, maze.goal)
      assert Worlds.fetch(:cue_t_maze) == maze
    end
  end

  describe "the agent's model" do
    test "is the same whichever arm pays, and undecided between them" do
      {left, _} = compile(%{}, Worlds.cue_t_maze(:left))
      {right, _} = compile(%{}, Worlds.cue_t_maze(:right))

      assert Map.take(left, [:a, :b, :c, :d]) == Map.take(right, [:a, :b, :c, :d])
      assert left.dims.n_states == 50
      assert Enum.sort(left.d, :desc) |> Enum.take(3) == [0.5, 0.5, 0.0]
    end

    test "is drawn as one probability per tile" do
      maze = Worlds.cue_t_maze()
      {bundle, _} = compile(%{}, maze)
      assert MazeView.describe_beliefs(maze, bundle.d) =~ "column 3, row 3 100.0%"
      assert MazeView.describe_maze(maze, maze.start) =~ "Cue at column 3, row 4"
    end
  end
end
