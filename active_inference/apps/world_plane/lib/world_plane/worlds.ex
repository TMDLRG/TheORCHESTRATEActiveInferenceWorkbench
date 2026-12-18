defmodule WorldPlane.Worlds do
  @moduledoc """
  Prebuilt mazes shipped with the MVP.

  Each entry satisfies the build-brief requirements for the MVP world set:
  map topology, start state, goal state, action vocabulary (cardinal moves),
  and observable channels. Terminal condition is "agent on goal".
  """

  alias WorldPlane.Maze

  @doc "Return all prebuilt worlds."
  @spec all() :: [Maze.t()]
  def all,
    do: [
      tiny_open_goal(),
      corridor_turns(),
      forked_paths(),
      deceptive_dead_end(),
      hierarchical_maze(),
      frog_pond(),
      cue_t_maze()
    ]

  @doc "Fetch by id."
  @spec fetch(atom()) :: Maze.t() | nil
  def fetch(id), do: Enum.find(all(), &(&1.id == id))

  def tiny_open_goal do
    Maze.from_rows(
      :tiny_open_goal,
      "Tiny Open Goal (3×3)",
      [
        "###",
        "S.G",
        "###"
      ],
      "Smallest solvable maze: a two-step corridor (S . G) to verify end-to-end plumbing."
    )
  end

  def corridor_turns do
    Maze.from_rows(
      :corridor_turns,
      "Corridor with Turns (5×5)",
      [
        "#####",
        "#S..#",
        "###.#",
        "#..G#",
        "#####"
      ],
      "A corridor with one turn: east, east, then south, south. Tests planning depth > 1."
    )
  end

  def forked_paths do
    Maze.from_rows(
      :forked_paths,
      "Forked Paths (7×6)",
      [
        "#######",
        "#S....#",
        "#.###.#",
        "#.#.#.#",
        "#...#G#",
        "#######"
      ],
      "A fork: the left branch is a dead end and the goal is reachable only through the right branch."
    )
  end

  def deceptive_dead_end do
    Maze.from_rows(
      :deceptive_dead_end,
      "Deceptive Dead End (7×6)",
      [
        "#######",
        "#.....#",
        "#.###.#",
        "#S..#G#",
        "#.###.#",
        "#######"
      ],
      "A real greedy trap: from the start, every step along the straight line toward the goal " <>
        "(east) reduces the Manhattan distance, but the corridor ends in a pocket at {3,3} " <>
        "whose only distance-reducing neighbour is a wall (a Manhattan local minimum). The route " <>
        "to the goal first moves AWAY (north, then east along the top). The goal-cue bearing " <>
        "never points into a wall, but at the start it points east, into the pocket."
    )
  end

  # Phase D — the 11×11 maze of the L5 example: the shortest way from start to goal
  # takes 16 moves, more than a plan of 3 moves can see. `WorldPlane.Regions` cuts it
  # into 18 regions of at most 3 tiles (the upper level of the two-level example plans
  # over them). Structurally still a Maze.t() so the existing Engine runs it unchanged.
  def hierarchical_maze do
    Maze.from_rows(
      :hierarchical_maze,
      "Hierarchical Maze (11×11)",
      [
        "###########",
        "#S....#...#",
        "#.###.#.#.#",
        "#.#...#.#.#",
        "#.#.###.#.#",
        "#.#.....#.#",
        "#.#####.#.#",
        "#.......#.#",
        "#.#######.#",
        "#........G#",
        "###########"
      ],
      "The L5 example's maze: the goal is 16 moves from the start, further than a plan of 3 moves can see."
    )
  end

  # G2 (RUNTIME_GAPS.md) -- multi-channel fixture.  A 5x3 pond exercises the
  # Jumping Frog cookbook lineage: recipes subscribe `:goal_cue`, `:tile`,
  # and `:wall_hit` as three observation channels and combine them under a
  # single generative model.  Structurally still a Maze so the Engine +
  # ObservationEncoder contracts stay unchanged.
  #
  # Issue #66: the goal cue is NOISY (`cue_noise`): a deterministic fraction of the
  # cues point the wrong way, so it can genuinely conflict with the exact tile and
  # wall evidence.
  #
  # Issue #321: in the old one-row pond the true cue was `:east` on every tile the
  # agent could reach, so the cue said nothing about where it was. The pond is open now
  # with the goal in the middle: the tiles left and right of the goal have the same
  # walls, and only the cue (east or west) tells them apart.
  def frog_pond do
    pond =
      Maze.from_rows(
        :frog_pond,
        "Frog Pond (5x3)",
        [
          ".....",
          "S.G..",
          "....."
        ],
        "Multi-channel pond: an open 5x3 pool with the goal in the middle, where recipes combine goal-bearing (visual), tile (auditory), and wall-hit (tactile) channels into one posterior. " <>
          "The tiles left and right of the goal look the same; only the cue separates them. " <>
          "The three tiles above the goal give one identical exact observation (same walls, same true cue), and so do the three below it; " <>
          "only where the agent has moved tells them apart. " <>
          "Its goal cue is noisy (cue_noise 0.25: a deterministic 25% of the cues point the wrong way), so the cue " <>
          "channel can genuinely conflict with the tile and wall evidence; the tile and wall channels stay exact."
      )

    %{pond | cue_noise: 0.25}
  end

  @doc """
  A T-maze with a cue: the agent does not know which arm pays.

  The start leads north to a junction with an arm on each side; one arm holds the goal, the
  other is a decoy that ends the episode with nothing. Next to the start is a cue alcove:
  standing on it the agent sees which side pays (`:west` or `:east`); nowhere else does the
  goal cue say anything. Going straight to an arm takes 2 steps and is right half the time;
  reading the cue first takes 4 and is right every time.

  `side` is the arm that pays, `:left` (default) or `:right`; `opts` may set
  `cue_shown: false` for a cue tile that shows nothing.
  """
  @spec cue_t_maze(:left | :right, keyword()) :: Maze.t()
  def cue_t_maze(side \\ :left, opts \\ []) when side in [:left, :right] do
    rows =
      case side do
        :left -> ["#####", "#G.D#", "##S##", "##C##", "#####"]
        :right -> ["#####", "#D.G#", "##S##", "##C##", "#####"]
      end

    {decoy, rows} = pull_glyph(rows, "D")
    {cue, rows} = pull_glyph(rows, "C")

    maze =
      Maze.from_rows(
        :cue_t_maze,
        "Cue T-Maze (5x5)",
        rows,
        "A T-maze with a cue and a trap. One arm of the T holds the goal; the other ends the episode " <>
          "with nothing, and the agent does not know which is which. A cue alcove next to the start " <>
          "shows the paying side. Straight to an arm: 2 steps, right half the time. Via the cue: 4 " <>
          "steps, right every time."
      )

    %{maze | cue_tile: cue, decoys: [decoy], cue_shown: Keyword.get(opts, :cue_shown, true)}
  end

  # `D` and `C` are glyphs of this module only: Maze.from_rows/4 knows `.` for them.
  defp pull_glyph(rows, glyph) do
    for {row, r} <- Enum.with_index(rows),
        {g, c} <- Enum.with_index(String.graphemes(row)),
        g == glyph,
        reduce: {nil, rows} do
      {_, acc} ->
        {{c, r}, List.update_at(acc, r, &String.replace(&1, glyph, ".", global: false))}
    end
  end
end
