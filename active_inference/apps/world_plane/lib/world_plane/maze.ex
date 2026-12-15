defmodule WorldPlane.Maze do
  @moduledoc """
  Maze data structure and pure update functions.

  A maze is a 2-D grid of tiles where each tile is one of:

      :empty | :wall | :start | :goal

  Coordinates are `{col, row}` with `{0, 0}` at the top-left.
  """

  @enforce_keys [:id, :name, :width, :height, :grid, :start, :goal, :description]
  defstruct [
    :id,
    :name,
    :width,
    :height,
    :grid,
    :start,
    :goal,
    :description,
    cue_noise: 0.0,
    cue_tile: nil,
    cue_shown: true,
    decoys: []
  ]

  @type tile :: :empty | :wall | :start | :goal
  @type coord :: {non_neg_integer(), non_neg_integer()}
  @type action :: :move_north | :move_south | :move_east | :move_west

  @type t :: %__MODULE__{
          id: atom(),
          name: String.t(),
          width: pos_integer(),
          height: pos_integer(),
          grid: %{coord() => tile()},
          start: coord(),
          goal: coord(),
          description: String.t(),
          cue_noise: float(),
          cue_tile: coord() | nil,
          cue_shown: boolean(),
          decoys: [coord()]
        }

  @doc "Build a maze from a list of strings. `#` = wall, `S` = start, `G` = goal, `.` = empty."
  @spec from_rows(atom(), String.t(), [String.t()], String.t()) :: t()
  def from_rows(id, name, rows, description) when is_list(rows) do
    case new(id, name, rows, description) do
      {:ok, maze} -> maze
      {:error, reason} -> raise ArgumentError, "Maze #{inspect(id)}: #{format_error(reason)}"
    end
  end

  @doc """
  Like `from_rows/4` but returns `{:error, reason}` for malformed input: no rows, an
  empty or ragged row, a glyph other than `# S G . <space>`, anything but exactly one
  `S` and one `G`, or start == goal (issue #289).
  """
  @spec new(atom(), String.t(), [String.t()], String.t()) :: {:ok, t()} | {:error, term()}
  def new(id, name, rows, description) do
    with :ok <- check_rows(rows), do: build(id, name, rows, description)
  end

  defp check_rows([]), do: {:error, :no_rows}

  defp check_rows(rows) do
    widths = rows |> Enum.map(&String.length/1) |> Enum.uniq()

    cond do
      not Enum.all?(rows, &is_binary/1) -> {:error, :rows_must_be_strings}
      widths == [0] -> {:error, :empty_rows}
      length(widths) > 1 -> {:error, {:ragged_rows, widths}}
      true -> :ok
    end
  end

  defp format_error({:ragged_rows, w}), do: "rows are not the same width (#{inspect(w)})"
  defp format_error(reason), do: inspect(reason)

  defp build(id, name, rows, description) do
    height = length(rows)
    width = rows |> List.first() |> String.length()

    {grid, start, goal, bad, starts, goals} =
      for {row, r} <- Enum.with_index(rows),
          {char, c} <- Enum.with_index(String.graphemes(row)),
          reduce: {%{}, nil, nil, [], 0, 0} do
        {grid, s, g, bad, starts, goals} ->
          tile =
            case char do
              "#" -> :wall
              "S" -> :start
              "G" -> :goal
              "." -> :empty
              " " -> :empty
              other -> {:bad_glyph, other}
            end

          case tile do
            {:bad_glyph, _} ->
              {grid, s, g, [{c, r, char} | bad], starts, goals}

            _ ->
              {Map.put(grid, {c, r}, tile), if(tile == :start, do: {c, r}, else: s),
               if(tile == :goal, do: {c, r}, else: g), bad,
               if(tile == :start, do: starts + 1, else: starts),
               if(tile == :goal, do: goals + 1, else: goals)}
          end
      end

    cond do
      bad != [] ->
        {:error, {:unknown_glyphs, Enum.reverse(bad)}}

      starts != 1 ->
        {:error, {:start_count, starts}}

      goals != 1 ->
        {:error, {:goal_count, goals}}

      start == goal ->
        {:error, :start_equals_goal}

      true ->
        {:ok,
         %__MODULE__{
           id: id,
           name: name,
           width: width,
           height: height,
           grid: grid,
           start: start,
           goal: goal,
           description: description
         }}
    end
  end

  @doc "Look up the tile at a coordinate. Coordinates out of bounds are walls."
  @spec tile_at(t(), coord()) :: tile()
  def tile_at(%__MODULE__{grid: g, width: w, height: h}, {c, r}) do
    cond do
      c < 0 or r < 0 or c >= w or r >= h -> :wall
      # an absent in-bounds cell is never walkable (issue #289)
      true -> Map.get(g, {c, r}, :wall)
    end
  end

  @doc "Apply a cardinal action to a coordinate. Walls and bounds block motion."
  @spec step(t(), coord(), action()) :: coord()
  def step(%__MODULE__{} = maze, {c, r}, action) do
    {dc, dr} =
      case action do
        :move_north -> {0, -1}
        :move_south -> {0, 1}
        :move_east -> {1, 0}
        :move_west -> {-1, 0}
        _ -> {0, 0}
      end

    candidate = {c + dc, r + dr}

    case tile_at(maze, candidate) do
      :wall -> {c, r}
      _ -> candidate
    end
  end

  @doc "Return `true` iff the given coord is the goal."
  @spec goal?(t(), coord()) :: boolean()
  def goal?(%__MODULE__{goal: g}, coord), do: coord == g

  @doc """
  `true` where the episode ends: on the goal, or on a decoy (the wrong arm of a cue maze,
  where the episode ends without the goal).
  """
  @spec terminal?(t(), coord()) :: boolean()
  def terminal?(%__MODULE__{decoys: decoys} = maze, coord),
    do: goal?(maze, coord) or coord in decoys

  @doc """
  The cue a cue maze shows on its cue tile: `:west` or `:east`, the side of the paying arm
  (`:unknown` when `cue_shown` is false). Anywhere else, and on a maze without a cue tile, it
  is `nil`.
  """
  @spec cue_at(t(), coord()) :: :west | :east | :unknown | nil
  def cue_at(%__MODULE__{cue_tile: tile} = maze, pos) when tile != nil and pos == tile do
    cond do
      not maze.cue_shown -> :unknown
      elem(maze.goal, 0) < elem(maze.start, 0) -> :west
      true -> :east
    end
  end

  def cue_at(_maze, _pos), do: nil

  @doc """
  Coarse goal-bearing from a coordinate, an atom in the cue vocabulary.

  Returns `:here` on the goal, otherwise the **dominant free direction toward
  the goal**: among the directions that reduce Manhattan distance to the goal
  and whose neighbouring tile is not a wall, the one along the larger axis gap
  (ties go to the vertical axis). It never points into a wall and every
  non-`:unknown` bearing is a legal move that reduces the distance. When every
  distance-reducing neighbour is a wall (a Manhattan local minimum) it returns
  `:unknown`.
  """
  @spec goal_bearing(t(), coord()) :: atom()
  def goal_bearing(%__MODULE__{goal: {gc, gr}} = maze, {c, r} = pos) do
    if {gc, gr} == pos do
      :here
    else
      dc = gc - c
      dr = gr - r

      [
        {abs(dr), 0, if(dr < 0, do: :north, else: :south), dr != 0},
        {abs(dc), 1, if(dc > 0, do: :east, else: :west), dc != 0}
      ]
      |> Enum.filter(fn {_gap, _tie, dir, reduces?} ->
        reduces? and wall?(maze, pos, dir) == :open
      end)
      |> Enum.sort_by(fn {gap, tie, _dir, _} -> {-gap, tie} end)
      |> case do
        [{_, _, dir, _} | _] -> dir
        [] -> :unknown
      end
    end
  end

  @doc """
  The goal cue the agent is actually shown: `goal_bearing/2`, except that a maze with
  `cue_noise > 0` corrupts it with that probability (a deterministic function of
  `seed`, so a run is reproducible): the cue then points in a wrong direction. The
  cue channel can therefore genuinely CONFLICT with the other evidence (issue #66).
  `:here` and `:unknown` are never corrupted.
  """
  @spec noisy_goal_bearing(t(), coord(), term()) :: atom()
  def noisy_goal_bearing(%__MODULE__{cue_noise: noise} = maze, pos, seed) do
    true_cue = goal_bearing(maze, pos)

    if noise > 0 and true_cue in [:north, :south, :east, :west] and
         :erlang.phash2({seed, pos}, 10_000) / 10_000 < noise do
      wrong = [:north, :south, :east, :west] -- [true_cue]
      Enum.at(wrong, :erlang.phash2({seed, pos, :dir}, length(wrong)))
    else
      true_cue
    end
  end

  @doc "Wall indicator for one side."
  @spec wall?(t(), coord(), :north | :south | :east | :west) :: :wall | :open
  def wall?(%__MODULE__{} = maze, {c, r}, dir) do
    neighbour =
      case dir do
        :north -> {c, r - 1}
        :south -> {c, r + 1}
        :east -> {c + 1, r}
        :west -> {c - 1, r}
      end

    case tile_at(maze, neighbour) do
      :wall -> :wall
      _ -> :open
    end
  end
end
