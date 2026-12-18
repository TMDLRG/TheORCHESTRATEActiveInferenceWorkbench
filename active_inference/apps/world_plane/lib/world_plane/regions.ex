defmodule WorldPlane.Regions do
  @moduledoc """
  Cuts a maze into regions: connected groups of at most three open tiles.

  The two-level example agent (L5, `docs/decisions/l5-two-level-model.md`) plans over
  these regions at its upper level, and a maze world can report the region the agent
  stands in as the optional observation channel `:region` (think of coloured floors).

  ## The rule

  Open tiles are taken in order of their tile index (`row * width + col`). The lowest
  open tile that has no region yet starts a new one; the region then grows breadth-first
  from it, looking north, south, east, west, until it holds `max_tiles` tiles or nothing
  free is left to reach. Regions are numbered `0, 1, 2, ...` in the order they are
  started. Start and goal play no part.

  Every region is connected, so from any of its tiles a neighbouring region is at most
  `max_tiles` steps away.

  The partition is a pure function of the maze's walls: the world and the agent's model
  builder (through `WorkbenchWeb.SpecCompiler`) call it separately and get the same map.
  """

  alias WorldPlane.Maze

  @default_tiles 3

  @typedoc "The region id of every open tile."
  @type t :: %{Maze.coord() => non_neg_integer()}

  @doc "Tiles a region holds at most by default (3)."
  @spec default_tiles() :: pos_integer()
  def default_tiles, do: @default_tiles

  @doc """
  The region of every open tile of `maze`: `%{{col, row} => region_id}`, ids `0..n-1`.

  `max_tiles` (default #{@default_tiles}) is the most tiles a region may hold.
  """
  @spec partition(Maze.t(), pos_integer()) :: t()
  def partition(%Maze{} = maze, max_tiles \\ @default_tiles)
      when is_integer(max_tiles) and max_tiles >= 1 do
    {regions, _count} =
      maze
      |> open_tiles()
      |> Enum.reduce({%{}, 0}, fn tile, {regions, next_id} ->
        if Map.has_key?(regions, tile),
          do: {regions, next_id},
          else: {grow(maze, regions, tile, next_id, max_tiles), next_id + 1}
      end)

    regions
  end

  @doc "How many regions a partition has."
  @spec count(t()) :: non_neg_integer()
  def count(regions) when is_map(regions),
    do: regions |> Map.values() |> Enum.uniq() |> length()

  @doc """
  The neighbours of every region, in ascending id order: `%{region => [region]}`.
  Two regions are neighbours when a tile of one is next to (north, south, east or west
  of) a tile of the other.
  """
  @spec neighbours(t()) :: %{non_neg_integer() => [non_neg_integer()]}
  def neighbours(regions) when is_map(regions) do
    empty = Map.new(Map.values(regions), &{&1, MapSet.new()})

    regions
    |> Enum.reduce(empty, fn {{c, r}, id}, acc ->
      for near <- [{c + 1, r}, {c, r + 1}],
          other = Map.get(regions, near),
          other != nil and other != id,
          reduce: acc do
        acc ->
          acc
          |> Map.update!(id, &MapSet.put(&1, other))
          |> Map.update!(other, &MapSet.put(&1, id))
      end
    end)
    |> Map.new(fn {id, set} -> {id, Enum.sort(set)} end)
  end

  @doc "The open tiles of `maze` in tile-index order (row by row)."
  @spec open_tiles(Maze.t()) :: [Maze.coord()]
  def open_tiles(%Maze{width: w, height: h} = maze) do
    for r <- 0..(h - 1)//1, c <- 0..(w - 1)//1, Maze.tile_at(maze, {c, r}) != :wall, do: {c, r}
  end

  # Breadth-first from `seed`: tiles join in the order they are reached, north, south,
  # east, west of the tile being looked at, until the region is full.
  defp grow(maze, regions, seed, id, max_tiles) do
    do_grow(maze, regions, :queue.from_list([seed]), MapSet.new([seed]), id, max_tiles)
  end

  defp do_grow(_maze, regions, _queue, _seen, _id, 0), do: regions

  defp do_grow(maze, regions, queue, seen, id, room) do
    case :queue.out(queue) do
      {:empty, _} ->
        regions

      {{:value, {c, r} = tile}, rest} ->
        regions = Map.put(regions, tile, id)

        {queue, seen} =
          [{c, r - 1}, {c, r + 1}, {c + 1, r}, {c - 1, r}]
          |> Enum.reduce({rest, seen}, fn near, {q, seen} ->
            if Maze.tile_at(maze, near) != :wall and not Map.has_key?(regions, near) and
                 not MapSet.member?(seen, near),
               do: {:queue.in(near, q), MapSet.put(seen, near)},
               else: {q, seen}
          end)

        do_grow(maze, regions, queue, seen, id, room - 1)
    end
  end
end
