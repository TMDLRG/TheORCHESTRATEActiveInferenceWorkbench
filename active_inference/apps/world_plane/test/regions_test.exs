defmodule WorldPlane.RegionsTest do
  @moduledoc """
  Gate T-regions of `docs/decisions/l5-two-level-model.md`: in every shipped maze and in
  50 seeded random mazes, regions are connected, hold 1 to 3 open tiles and cover all open
  tiles; every neighbouring region is within 3 steps of every tile of a region and no
  region has more than eight neighbours (the upper level's exit slots).
  """
  use ExUnit.Case, async: true

  alias WorldPlane.{Maze, Regions, Worlds}

  # 50 mazes: wall densities 0, 0.2 and 0.3, sizes 3 to 12, from one seeded stream.
  defp random_mazes do
    {mazes, _rng} =
      Enum.map_reduce(1..50, :rand.seed_s(:exsss, {20, 26, 1217}), fn n, rng ->
        density = Enum.at([0.0, 0.2, 0.3], rem(n, 3))
        {w, rng} = :rand.uniform_s(10, rng)
        {h, rng} = :rand.uniform_s(10, rng)
        {w, h} = {w + 2, h + 2}

        {cells, rng} =
          Enum.map_reduce(1..(w * h), rng, fn _, rng ->
            {u, rng} = :rand.uniform_s(rng)
            {if(u < density, do: "#", else: "."), rng}
          end)

        # The first two open cells become start and goal (the partition uses neither).
        {cells, _} =
          Enum.map_reduce(cells, ["S", "G"], fn
            ".", [glyph | rest] -> {glyph, rest}
            cell, left -> {cell, left}
          end)

        rows = cells |> Enum.chunk_every(w) |> Enum.map(&Enum.join/1)

        case Maze.new(:"random_#{n}", "random #{n}", rows, "seeded random maze") do
          {:ok, maze} -> {maze, rng}
          # Fewer than two open cells: an open maze of that size instead.
          {:error, _} -> {open_maze(n, w, h), rng}
        end
      end)

    mazes
  end

  defp open_maze(n, w, h) do
    rows =
      for r <- 0..(h - 1) do
        for c <- 0..(w - 1), into: "" do
          cond do
            {c, r} == {0, 0} -> "S"
            {c, r} == {w - 1, h - 1} -> "G"
            true -> "."
          end
        end
      end

    Maze.from_rows(:"random_#{n}", "random #{n}", rows, "open maze")
  end

  defp steps_between(maze, from, targets) do
    targets = MapSet.new(targets)
    bfs(maze, [{from, 0}], MapSet.new([from]), targets)
  end

  defp bfs(_maze, [], _seen, _targets), do: :unreachable

  defp bfs(maze, [{{c, r} = tile, d} | rest], seen, targets) do
    if MapSet.member?(targets, tile) do
      d
    else
      near =
        for n <- [{c, r - 1}, {c, r + 1}, {c + 1, r}, {c - 1, r}],
            Maze.tile_at(maze, n) != :wall,
            not MapSet.member?(seen, n),
            do: n

      bfs(
        maze,
        rest ++ Enum.map(near, &{&1, d + 1}),
        MapSet.union(seen, MapSet.new(near)),
        targets
      )
    end
  end

  defp check!(maze) do
    regions = Regions.partition(maze)
    open = Regions.open_tiles(maze)
    by_region = Enum.group_by(regions, &elem(&1, 1), &elem(&1, 0))
    neighbours = Regions.neighbours(regions)

    # Covers all open tiles and nothing else; ids are 0..n-1.
    assert regions |> Map.keys() |> Enum.sort() == Enum.sort(open), "#{maze.id}: cover"
    assert by_region |> Map.keys() |> Enum.sort() == Enum.to_list(0..(map_size(by_region) - 1)//1)
    assert Regions.count(regions) == map_size(by_region)

    for {id, tiles} <- by_region do
      assert length(tiles) in 1..3, "#{maze.id}: region #{id} holds #{length(tiles)} tiles"

      # Connected within the region: every tile reaches every other through region tiles.
      inside = %{
        maze
        | grid: Map.new(maze.grid, fn {t, k} -> {t, if(t in tiles, do: k, else: :wall)} end)
      }

      for a <- tiles, b <- tiles do
        assert steps_between(inside, a, [b]) != :unreachable,
               "#{maze.id}: region #{id} is not connected"
      end

      near = Map.fetch!(neighbours, id)
      assert length(near) <= 8, "#{maze.id}: region #{id} has #{length(near)} neighbours"

      # Every neighbouring region is within 3 steps of every tile of the region.
      for other <- near, tile <- tiles do
        steps = steps_between(maze, tile, Map.fetch!(by_region, other))

        assert steps in 1..3,
               "#{maze.id}: region #{other} is #{steps} steps from #{inspect(tile)}"
      end
    end

    map_size(by_region)
  end

  test "T-regions: every shipped maze" do
    counts = for maze <- Worlds.all(), into: %{}, do: {maze.id, check!(maze)}
    # One region: the lower level runs alone there.
    assert counts.tiny_open_goal == 1
    assert counts.hierarchical_maze == 18
  end

  test "T-regions: 50 seeded random mazes at wall densities 0, 0.2 and 0.3" do
    mazes = random_mazes()
    assert length(mazes) == 50
    for maze <- mazes, do: check!(maze)
  end

  test "the hierarchical maze's partition is this one (the order is part of the model)" do
    maze = Worlds.hierarchical_maze()
    regions = Regions.partition(maze)

    # Breadth-first from the lowest free tile index, north, south, east, west.
    assert regions[{1, 1}] == 0
    assert regions[maze.start] == 0
    assert Regions.partition(maze) == regions
    assert Regions.partition(maze, 3) == regions

    by_region =
      regions
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Map.new(fn {id, tiles} -> {id, Enum.sort(tiles)} end)

    # The whole map, literally: 18 regions, the start in region 0, the goal in region 14.
    assert by_region == %{
             0 => [{1, 1}, {1, 2}, {2, 1}],
             1 => [{3, 1}, {4, 1}, {5, 1}],
             2 => [{7, 1}, {7, 2}, {8, 1}],
             3 => [{9, 1}, {9, 2}, {9, 3}],
             4 => [{4, 3}, {5, 2}, {5, 3}],
             5 => [{1, 3}, {1, 4}, {1, 5}],
             6 => [{3, 3}, {3, 4}, {3, 5}],
             7 => [{7, 3}, {7, 4}, {7, 5}],
             8 => [{9, 4}, {9, 5}, {9, 6}],
             9 => [{4, 5}, {5, 5}, {6, 5}],
             10 => [{1, 6}, {1, 7}, {1, 8}],
             11 => [{6, 7}, {7, 6}, {7, 7}],
             12 => [{2, 7}, {3, 7}, {4, 7}],
             13 => [{5, 7}],
             14 => [{9, 7}, {9, 8}, {9, 9}],
             15 => [{1, 9}, {2, 9}, {3, 9}],
             16 => [{4, 9}, {5, 9}, {6, 9}],
             17 => [{7, 9}, {8, 9}]
           }

    assert regions[maze.goal] == 14

    # Neighbours in ascending id order: the upper level's exit slots follow this order.
    assert Regions.neighbours(regions) == %{
             0 => [1, 5],
             1 => [0, 4],
             2 => [3, 7],
             3 => [2, 8],
             4 => [1, 6],
             5 => [0, 10],
             6 => [4, 9],
             7 => [2, 9, 11],
             8 => [3, 14],
             9 => [6, 7],
             10 => [5, 12, 15],
             11 => [7, 13],
             12 => [10, 13],
             13 => [11, 12],
             14 => [8, 17],
             15 => [10, 16],
             16 => [15, 17],
             17 => [14, 16]
           }
  end

  test "start and goal play no part, and a smaller size gives smaller regions" do
    maze = Worlds.forked_paths()
    swapped = %{maze | start: maze.goal, goal: maze.start}
    assert Regions.partition(swapped) == Regions.partition(maze)

    singles = Regions.partition(maze, 1)
    assert Regions.count(singles) == length(Regions.open_tiles(maze))
  end

  test "a row end is not next to the start of the following row" do
    # Two open tiles: the last of row 0 and the first of row 1. They do not touch.
    {:ok, maze} = Maze.new(:wrap, "wrap", ["##S", "G##"], "row wrap")
    regions = Regions.partition(maze)
    assert Regions.count(regions) == 2
    assert Regions.neighbours(regions) == %{0 => [], 1 => []}
  end
end
