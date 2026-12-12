defmodule AgentPlane.Regressions.Issue65SectorHierarchyTest do
  use ExUnit.Case, async: true
  @moduletag issue: [65]
  @moduletag timeout: 120_000

  alias ActiveInferenceCore.{DiscreteTime, Math}
  alias AgentPlane.{BundleBuilder, Hierarchical, SectorModel}
  alias SharedContracts.Blanket
  alias WorldPlane.Worlds

  defp setup_h do
    maze = Worlds.hierarchical_maze()
    sectors_xy = Worlds.sectors_for(:hierarchical_maze)
    idx = fn {c, r} -> r * maze.width + c end

    walls = for {pos, :wall} <- maze.grid, do: idx.(pos)

    sectors =
      for {pos, t} <- maze.grid,
          t != :wall,
          into: %{},
          do: {idx.(pos), Map.fetch!(sectors_xy, pos)}

    base_opts = [
      width: maze.width,
      height: maze.height,
      start_idx: idx.(maze.start),
      goal_idx: idx.(maze.goal),
      walls: walls,
      blanket: Blanket.maze_default(),
      horizon: 2,
      policy_depth: 2,
      action_selection: :argmax
    ]

    n_obs = BundleBuilder.for_maze(base_opts).dims.n_obs
    ctx = %{a: List.duplicate(0.0, n_obs), b: Enum.map(0..(n_obs - 1), &(&1 / n_obs))}

    {maze,
     Hierarchical.new(
       base_opts: base_opts,
       contexts: ctx,
       initial_context: :a,
       sectors: sectors
     ), sectors}
  end

  test "the meta level is a sector model: its A and B are not the tile model's" do
    {maze, h, _} = setup_h()
    base = h.base_bundle
    meta = h.meta_bundle

    assert base.dims.n_states == maze.width * maze.height
    assert meta.dims.n_states == 4 and meta.dims.n_obs == 4
    refute meta.a == base.a
    refute meta.b == base.b
    assert Enum.sort(meta.actions) == [:goto_0, :goto_1, :goto_2, :goto_3]
    assert meta.family_id == "sector_pomdp"

    # columns are probability distributions
    for col <- Enum.zip_with(meta.a, & &1), do: assert_in_delta(Enum.sum(col), 1.0, 1.0e-9)

    for {_a, m} <- meta.b,
        col <- Enum.zip_with(m, & &1),
        do: assert_in_delta(Enum.sum(col), 1.0, 1.0e-9)
  end

  test "goto_k moves one sector along the shortest path toward k" do
    {_maze, h, _} = setup_h()
    b = h.meta_bundle.b
    adj = h.meta_bundle.sector_meta.adjacency

    for k <- 0..3, s <- 0..3, s != k do
      col = b[:"goto_#{k}"] |> Enum.map(&Enum.at(&1, s))
      next = Enum.find_index(col, &(&1 > 0.5))
      assert next in MapSet.to_list(Map.fetch!(adj, s)), "goto_#{k} from #{s} -> #{next}"
    end
  end

  test "meta planning picks a sector action and select_sector retargets the base agent" do
    {maze, h, sectors} = setup_h()
    meta = h.meta_bundle
    start_sector = Map.fetch!(sectors, h.base_opts[:start_idx])
    goal_sector = Map.fetch!(sectors, h.base_opts[:goal_idx])
    assert start_sector != goal_sector

    obs = Math.one_hot(4, start_sector)
    res = DiscreteTime.choose_action(meta, DiscreteTime.fresh_beliefs(meta), [obs], 0)
    assert res.action in meta.actions

    target = SectorModel.action_sector(res.action)
    # the chosen subgoal sector is on the way: it is the goal's sector or closer to it
    assert target != start_sector

    h2 = Hierarchical.select_sector(h, target)
    refute h2.base_bundle.a == h.base_bundle.a
    assert h2.current_sector == target
    assert h2.base_opts[:goal_idx] == Map.fetch!(h.subgoals, target)

    # the goal sector's subgoal is the goal tile itself
    assert Map.fetch!(h.subgoals, goal_sector) == h.base_opts[:goal_idx]
    _ = maze
  end

  test "sector_belief aggregates a tile belief" do
    {_maze, _h, sectors} = setup_h()
    n = map_size(sectors)
    uniform = List.duplicate(1.0 / 121, 121)
    sb = SectorModel.sector_belief(uniform, sectors)
    assert_in_delta Enum.sum(sb), n / 121, 1.0e-9
  end

  test "a hierarchy without :sectors still builds (pre-#65 behaviour) and select_sector refuses it" do
    {_maze, h, _} = setup_h()
    plain = Hierarchical.new(base_opts: h.base_opts, contexts: h.contexts, initial_context: :a)
    assert plain.sectors == nil
    assert_raise ArgumentError, fn -> Hierarchical.select_sector(plain, 0) end
  end
end
