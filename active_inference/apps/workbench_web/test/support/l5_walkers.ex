defmodule WorkbenchWeb.L5Walkers do
  @moduledoc """
  Scripted walkers that stand in for the agent while the L5 experiment harness is
  debugged and smoke-tested (`docs/decisions/l5-two-level-model.md`, section 4: "Before
  the freeze the harness is debugged only with scripted walkers").

  A walker is not an agent: it has no beliefs and no model. It moves through the real maze
  world by a fixed rule and fills in the trace's upper-level columns from the true region,
  so that the whole pipeline (parallel runs, checks, trace, recomputation, gates) can be
  exercised without a single multi-step run of the two-level agent.

  Rules, by the arm a walker stands in for:

    * H, FL, FL1 — steered: with probability 0.9 (H) or 0.8 a step on a shortest path to
      the goal, else a random move.
    * F0 — random moves until the goal is 2 tiles away, then straight to it.
    * R — steered to a uniformly random neighbouring region, drawn anew at each "upper
      step" (arm R's rule).
  """

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Engine, Maze, Regions, Worlds}

  @moves [move_north: {0, -1}, move_south: {0, 1}, move_east: {1, 0}, move_west: {-1, 0}]
  @two_level_arms [:H, :F0, :R]

  @doc "The rule of the walker that stands in for `arm`."
  @spec rule(atom()) :: {:steered, float()} | :random | :random_region
  def rule(:H), do: {:steered, 0.9}
  def rule(:F0), do: :random
  def rule(:R), do: :random_region
  def rule(_flat), do: {:steered, 0.8}

  @doc """
  One run of a walker: `%{run: run, rows: [row], first_belief: nil}`, the same shape the
  agent runner returns. `opts[:max_steps]` (default 60) is the move budget;
  `opts[:certainty]` overrides the certainty a walker reports (a test of the harness's
  T-certain check); `opts[:raise_at]` makes the walker raise at that step (a test of the
  abort path).
  """
  @spec run(map(), keyword()) :: map()
  def run(%{maze: maze_id, arm: arm, seed: seed} = run, opts \\ []) do
    maze = Worlds.fetch(maze_id)
    regions = Regions.partition(maze)

    world = %{
      maze: maze,
      regions: regions,
      neighbours: Regions.neighbours(regions),
      to_goal: distances(maze, [maze.goal]),
      n_regions: Regions.count(regions)
    }

    blanket = Blanket.with_region_channel(Blanket.maze_default(), world.n_regions)

    {:ok, engine} =
      Engine.start_link(
        maze: maze,
        blanket: blanket,
        run_id: "l5-walker-#{maze_id}-#{arm}-#{seed}-#{System.unique_integer([:positive])}"
      )

    rng = :rand.seed_s(:exsss, {seed, :erlang.phash2(arm), 20_261_217})

    try do
      rows =
        walk(engine, world, run, rule(arm), rng, nil, 1, Keyword.get(opts, :max_steps, 60), opts)

      %{run: run, rows: rows, first_belief: nil}
    after
      Engine.stop(engine)
    end
  end

  defp walk(_engine, _world, _run, _rule, _rng, _upper, step, max, _opts) when step > max, do: []

  defp walk(engine, world, run, rule, rng, upper, step, max, opts) do
    if Keyword.get(opts, :raise_at) == step, do: raise("scripted failure at step #{step}")

    obs = Engine.current_observation(engine)
    before = Engine.peek(engine).pos

    if obs.terminal? do
      []
    else
      region = Map.fetch!(world.regions, before)
      {upper, rng} = upper_step(upper, world, rule, before, region, step - 1, rng)
      {action, rng} = choose(rule, world, before, upper, rng)

      {:ok, next} =
        Engine.apply_action(engine, %ActionPacket{t: step - 1, action: action, agent_id: "walker"})

      after_ = Engine.peek(engine).pos
      two_level? = run.arm in @two_level_arms

      row = %{
        "maze" => Atom.to_string(run.maze),
        "arm" => Atom.to_string(run.arm),
        "seed" => run.seed,
        "step" => step,
        "tile_before" => Tuple.to_list(before),
        "tile_after" => Tuple.to_list(after_),
        "action" => Atom.to_string(action),
        "blocked" => before == after_,
        "goal_bit" => obs.channels.goal_cue == :here or obs.channels.tile == :goal,
        "hit_bit" => obs.channels.wall_hit == :hit,
        "region" => obs.channels.region,
        "p_first" => nil,
        "current_region" => if(two_level?, do: region),
        "certainty" => if(two_level?, do: Keyword.get(opts, :certainty, 1.0)),
        "upper_ran" => if(two_level?, do: upper.ran?),
        "ticks_since" => if(two_level?, do: upper.ticks_since),
        "upper_q_pi" => nil,
        "m" => if(two_level?, do: upper.m),
        "drawn" => if(run.arm == :R and upper.ran?, do: upper.target),
        "upper_belief_gap" => if(two_level?, do: 0.0),
        "upper_f_spread" => if(two_level?, do: 0.0),
        "terminal" => next.terminal?,
        "ms" => 0.0
      }

      [row | walk(engine, world, run, rule, rng, upper, step + 1, max, opts)]
    end
  end

  # The walker's stand-in for the upper level's schedule: first tick, a new region, or 3
  # ticks after the last one.
  defp upper_step(upper, world, rule, pos, region, t, rng) do
    due? = is_nil(upper) or upper.region != region or t - upper.t >= 3

    if due? do
      {target, rng} = target(rule, world, pos, region, rng)

      m =
        for s <- 0..(world.n_regions - 1)//1 do
          cond do
            target == region and s == region -> 1.0
            s == target -> 0.9
            s == region -> 0.1
            true -> 0.0
          end
        end

      {%{region: region, t: t, target: target, m: m, ran?: true, ticks_since: 0}, rng}
    else
      {%{upper | ran?: false, ticks_since: t - upper.t}, rng}
    end
  end

  # The region the walker names at an upper step.
  defp target(:random_region, world, _pos, region, rng) do
    case Map.fetch!(world.neighbours, region) do
      [] ->
        {region, rng}

      near ->
        {k, rng} = :rand.uniform_s(length(near), rng)
        {Enum.at(near, k - 1), rng}
    end
  end

  defp target(_rule, world, pos, region, rng) do
    # The first other region on a shortest path to the goal (the current one at the goal).
    {next_region(world, pos, region), rng}
  end

  defp next_region(world, pos, region) do
    case toward(world.maze, world.to_goal, pos) do
      nil ->
        region

      {_action, next} ->
        case Map.fetch!(world.regions, next) do
          ^region -> next_region(world, next, region)
          other -> other
        end
    end
  end

  defp choose({:steered, p}, world, pos, _upper, rng) do
    {u, rng} = :rand.uniform_s(rng)

    case u < p && toward(world.maze, world.to_goal, pos) do
      {action, _next} -> {action, rng}
      _ -> random_move(rng)
    end
  end

  defp choose(:random, world, pos, _upper, rng) do
    case Map.get(world.to_goal, pos) do
      d when is_integer(d) and d <= 2 ->
        {action, _next} = toward(world.maze, world.to_goal, pos)
        {action, rng}

      _ ->
        random_move(rng)
    end
  end

  defp choose(:random_region, world, pos, upper, rng) do
    tiles = for {tile, region} <- world.regions, region == upper.target, do: tile

    case toward(world.maze, distances(world.maze, tiles), pos) do
      {action, _next} -> {action, rng}
      nil -> random_move(rng)
    end
  end

  defp random_move(rng) do
    {k, rng} = :rand.uniform_s(length(@moves), rng)
    {@moves |> Enum.at(k - 1) |> elem(0), rng}
  end

  # The first move (north, south, east, west) that brings `pos` one step closer, with the
  # tile it leads to; nil where nothing is closer (on a target, or cut off from it).
  defp toward(maze, distance, {c, r} = pos) do
    here = Map.get(distance, pos)

    Enum.find_value(@moves, fn {action, {dc, dr}} ->
      next = {c + dc, r + dr}

      if is_integer(here) and Maze.tile_at(maze, next) != :wall and
           Map.get(distance, next) == here - 1,
         do: {action, next}
    end)
  end

  @doc "Steps from every open tile to the nearest of `targets` (breadth-first)."
  @spec distances(Maze.t(), [Maze.coord()]) :: %{Maze.coord() => non_neg_integer()}
  def distances(maze, targets) do
    spread(maze, targets, Map.new(targets, &{&1, 0}))
  end

  defp spread(_maze, [], seen), do: seen

  defp spread(maze, frontier, seen) do
    {next, seen} =
      Enum.reduce(frontier, {[], seen}, fn {c, r} = tile, {next, seen} ->
        d = Map.fetch!(seen, tile) + 1

        for {_action, {dc, dr}} <- @moves,
            near = {c + dc, r + dr},
            Maze.tile_at(maze, near) != :wall,
            not Map.has_key?(seen, near),
            reduce: {next, seen} do
          {next, seen} -> {[near | next], Map.put(seen, near, d)}
        end
      end)

    spread(maze, Enum.reverse(next), seen)
  end
end
