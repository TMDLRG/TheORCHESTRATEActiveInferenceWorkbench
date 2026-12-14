defmodule AgentPlane.Regressions.Issue322Test do
  @moduledoc """
  #322: with a tile -> sector mapping that covers walls (as `Worlds.sectors_for/1`
  does), sector subgoals could be wall tiles, and adjacency started from walls and
  wrapped around the row end, joining sectors that do not touch.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [322]

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.{Hierarchical, SectorModel}
  alias SharedContracts.Blanket
  alias WorldPlane.Worlds

  defp adjacency(width, height, sectors, walls, start, goal) do
    SectorModel.build(
      width: width,
      height: height,
      walls: walls,
      sectors: sectors,
      start_idx: start,
      goal_idx: goal
    ).sector_meta.adjacency
  end

  test "the last tile of a row is not adjacent to the first tile of the next" do
    assert adjacency(3, 2, %{2 => 0, 3 => 1}, [], 2, 3) == %{}
  end

  test "a wall tile does not make its sector adjacent to anything" do
    # Sector 0 = wall 0 plus tile 3; sector 1 = tile 1, which only touches the wall.
    assert adjacency(3, 2, %{0 => 0, 1 => 1, 3 => 0}, [0], 3, 1) == %{}
  end

  test "open neighbours across a sector border are still adjacent" do
    assert adjacency(3, 1, %{0 => 0, 1 => 1}, [2], 0, 1) ==
             %{0 => MapSet.new([1]), 1 => MapSet.new([0])}
  end

  test "a sector made only of walls is rejected" do
    assert_raise ArgumentError, fn -> adjacency(3, 1, %{0 => 0, 1 => 1}, [1], 0, 0) end
  end

  defp hierarchy(extra \\ []) do
    maze = Worlds.hierarchical_maze()
    idx = fn {c, r} -> r * maze.width + c end
    walls = for {pos, :wall} <- maze.grid, do: idx.(pos)
    # The shipped mapping, unfiltered: it covers the walls too.
    sectors =
      for {pos, s} <- Worlds.sectors_for(:hierarchical_maze), into: %{}, do: {idx.(pos), s}

    base_opts = [
      width: maze.width,
      height: maze.height,
      start_idx: idx.(maze.start),
      goal_idx: idx.(maze.goal),
      walls: walls,
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1
    ]

    n_obs = AgentPlane.BundleBuilder.for_maze(base_opts).dims.n_obs

    h =
      Hierarchical.new(
        [
          base_opts: base_opts,
          contexts: %{a: List.duplicate(0.0, n_obs)},
          initial_context: :a,
          sectors: sectors
        ] ++ extra
      )

    {h, MapSet.new(walls)}
  end

  test "no sector's subgoal is a wall, with the shipped mapping" do
    {h, walls} = hierarchy()

    for {sector, tile} <- h.subgoals do
      refute MapSet.member?(walls, tile), "sector #{sector} -> wall tile #{tile}"
      assert h.sectors[tile] == sector
      assert Hierarchical.select_sector(h, sector).base_opts[:goal_idx] == tile
    end

    assert map_size(h.subgoals) == 4
  end

  test "a subgoal override on a wall is rejected" do
    {_h, walls} = hierarchy()
    wall = walls |> Enum.sort() |> hd()

    assert_raise ArgumentError, fn -> hierarchy(subgoals: %{0 => wall}) end
  end

  test "expected free energy rejects a preference vector of the wrong length" do
    a = [[0.9, 0.1], [0.1, 0.9]]
    chain = [[0.5, 0.5], [0.5, 0.5]]

    assert_raise ArgumentError, fn ->
      DiscreteTime.expected_free_energy(chain, a, [-1.0, -1.0, -1.0], 0)
    end
  end
end
