defmodule AgentPlane.TwoLevelFixture do
  @moduledoc """
  Builds the two-level model (L5) for a shipped maze the way
  `WorkbenchWeb.SpecCompiler` builds it for the L5 example (plans 3 deep, preference
  strength 4), and sets up single decisions from set beliefs.

  `apps/workbench_web/test/regressions/l5_two_level_compile_test.exs` checks that this
  fixture's bundle IS the compiled example's, so the gates that use it test what ships.
  """

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.HierarchicalPlan
  alias AgentPlane.BundleBuilder.TwoLevel
  alias ActiveInferenceCore.Math, as: M
  alias SharedContracts.Blanket
  alias WorldPlane.{Regions, Worlds}

  @doc "The shipped mazes without a hidden context (all but the cue maze)."
  def mazes, do: Enum.filter(Worlds.all(), &is_nil(&1.cue_tile))

  def idx(maze, {c, r}), do: r * maze.width + c
  def pos(maze, idx), do: {rem(idx, maze.width), div(idx, maze.width)}

  @doc "Region of every open tile, by tile index (the world's own partition)."
  def regions(maze),
    do: Map.new(Regions.partition(maze), fn {pos, id} -> {idx(maze, pos), id} end)

  def blanket(maze) do
    Blanket.with_region_channel(Blanket.maze_default(), Regions.count(Regions.partition(maze)))
  end

  def walls(maze), do: for({tile, :wall} <- maze.grid, do: idx(maze, tile)) |> Enum.sort()

  def opts(maze) do
    [
      width: maze.width,
      height: maze.height,
      start_idx: idx(maze, maze.start),
      goal_idx: idx(maze, maze.goal),
      walls: walls(maze),
      blanket: blanket(maze),
      regions: regions(maze),
      horizon: 3,
      policy_depth: 3,
      preference_strength: 4.0
    ]
  end

  def bundle(maze, extra \\ []), do: TwoLevel.build(Keyword.merge(opts(maze), extra))

  def agent(bundle, maze, id \\ "two-level"),
    do: ActiveInferenceAgent.fresh(id, bundle, blanket(maze), goal_idx: idx(maze, maze.goal))

  @doc """
  The agent certain that it stands on `tile` at tick `t`, holding `upper` (nil: no upper
  step yet). No observation: the decision is taken from the set belief alone.
  """
  def at(agent, tile, t \\ 0, upper \\ nil) do
    n = length(agent.state.bundle.d)

    %{
      agent
      | state: %{
          agent.state
          | marginal_state_belief: M.one_hot(n, tile),
            t: t,
            obs_history: [],
            last_action: nil,
            upper: upper
        }
    }
  end

  @doc "A tile belief split over tiles: `%{tile => p}`."
  def believing(agent, split, t \\ 0) do
    n = length(agent.state.bundle.d)
    belief = for s <- 0..(n - 1), do: Map.get(split, s, 0.0)

    %{
      agent
      | state: %{
          agent.state
          | marginal_state_belief: belief,
            t: t,
            obs_history: [],
            last_action: nil
        }
    }
  end

  @doc "Run `HierarchicalPlan`; `{:ok, agent}` or `{:error, jido_error}`."
  def decide(agent, params \\ %{}) do
    {next, directives} = ActiveInferenceAgent.cmd(agent, {HierarchicalPlan, params})

    case Enum.find(directives, &match?(%Jido.Agent.Directive.Error{}, &1)) do
      nil -> {:ok, next}
      %{error: error} -> {:error, error}
    end
  end

  def decide!(agent, params \\ %{}) do
    {:ok, next} = decide(agent, params)
    next
  end

  @doc "P(first action) of the lower level's plan posterior."
  def first_actions(agent) do
    agent.state.bundle.policies
    |> Enum.zip(agent.state.policy_posterior)
    |> Enum.reduce(%{}, fn {[first | _], p}, acc -> Map.update(acc, first, p, &(&1 + p)) end)
  end

  @doc "A held `:upper` field as the action leaves it after a step in `region` at tick `t`."
  def held(bundle, region, t) do
    two_level = bundle.two_level
    step = TwoLevel.upper_step(two_level.upper, M.one_hot(two_level.n_regions, region))

    %{
      region: region,
      updated_t: t,
      message: step.message,
      predicted_message: step.message,
      policy_posterior: step.policy_posterior,
      f: step.f,
      belief: step.belief,
      q: M.one_hot(two_level.n_regions, region),
      current_region: region,
      certainty: 1.0,
      ran?: true,
      ticks_since: 0,
      drawn: nil
    }
  end

  @doc "Shortest region-graph distance from every region to `target`."
  def region_distances(neighbours, target) do
    walk = fn walk, frontier, seen ->
      next =
        for s <- frontier,
            n <- Map.get(neighbours, s, []),
            not Map.has_key?(seen, n),
            uniq: true,
            do: n

      if next == [] do
        seen
      else
        d = seen[hd(frontier)] + 1
        walk.(walk, next, Enum.reduce(next, seen, &Map.put(&2, &1, d)))
      end
    end

    walk.(walk, [target], %{target => 0})
  end

  @doc """
  `n` seeded random mazes: wall densities 0, 0.2 and 0.3, sizes 3 to 12, one stream.
  The first two open cells are start and goal.
  """
  def random_mazes(n) do
    {mazes, _rng} =
      Enum.map_reduce(1..n, :rand.seed_s(:exsss, {20, 26, 1217}), fn k, rng ->
        density = Enum.at([0.0, 0.2, 0.3], rem(k, 3))
        {w, rng} = :rand.uniform_s(10, rng)
        {h, rng} = :rand.uniform_s(10, rng)
        {w, h} = {w + 2, h + 2}

        {cells, rng} =
          Enum.map_reduce(1..(w * h), rng, fn _, rng ->
            {u, rng} = :rand.uniform_s(rng)
            {if(u < density, do: "#", else: "."), rng}
          end)

        {cells, _} =
          Enum.map_reduce(cells, ["S", "G"], fn
            ".", [glyph | rest] -> {glyph, rest}
            cell, left -> {cell, left}
          end)

        rows = cells |> Enum.chunk_every(w) |> Enum.map(&Enum.join/1)

        case WorldPlane.Maze.new(:"random_#{k}", "random #{k}", rows, "seeded random maze") do
          {:ok, maze} -> {maze, rng}
          {:error, _} -> {nil, rng}
        end
      end)

    Enum.reject(mazes, &is_nil/1)
  end

  @doc "The moves from open tiles next to the goal onto it: `[{tile, action}]`."
  def onto_goal(maze) do
    {gc, gr} = maze.goal

    for {action, {dc, dr}} <- [
          move_north: {0, 1},
          move_south: {0, -1},
          move_east: {-1, 0},
          move_west: {1, 0}
        ],
        from = {gc + dc, gr + dr},
        WorldPlane.Maze.tile_at(maze, from) != :wall,
        do: {idx(maze, from), action}
  end
end
