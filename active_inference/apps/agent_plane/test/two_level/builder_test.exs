Code.require_file("../support/two_level_helper.exs", __DIR__)

defmodule AgentPlane.TwoLevel.BuilderTest do
  @moduledoc """
  Construction checks of the two-level model (L5), `docs/decisions/l5-two-level-model.md`
  section 3: T-index (index order and transposes), the wall and one-region cases, the
  size limit and what the builder refuses.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.{BundleBuilder, BundleValidator, RegionObsAdapter}
  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.TwoLevelFixture, as: Fixture
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Engine, Regions, Worlds}

  @moduletag timeout: 300_000

  defp flat(maze) do
    BundleBuilder.for_maze(
      Fixture.opts(maze)
      |> Keyword.delete(:regions)
      |> Keyword.put(:blanket, Blanket.maze_default())
    )
  end

  defp column(matrix, s), do: Enum.map(matrix, &Enum.at(&1, s))

  describe "T-index" do
    test "A summed over regions is for_maze's A without its cue and start bits" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        r = bundle.two_level.n_regions

        collapsed =
          flat(maze).a
          |> Enum.chunk_every(10)
          |> Enum.map(&Enum.zip_with(&1, fn xs -> Enum.sum(xs) end))

        over_regions =
          bundle.a
          |> Enum.chunk_every(r)
          |> Enum.map(&Enum.zip_with(&1, fn xs -> Enum.sum(xs) end))

        assert length(over_regions) == 64

        for {mine, theirs} <- Enum.zip(over_regions, collapsed),
            {x, y} <- Enum.zip(mine, theirs) do
          assert_in_delta x, y, 1.0e-12, "#{maze.id}"
        end
      end
    end

    test "A summed over the base codes is the region likelihood: 0.95 on the tile's own region" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        %{n_regions: r, region_of: region_of} = bundle.two_level
        n = bundle.dims.n_states

        # over_base[region][tile]
        over_base =
          for region <- 0..(r - 1) do
            for base <- 0..63, reduce: List.duplicate(0.0, n) do
              acc -> M.add(acc, Enum.at(bundle.a, RegionObsAdapter.obs_index(base, region, r)))
            end
          end

        for tile <- 0..(n - 1), region <- 0..(r - 1) do
          p = over_base |> Enum.at(region) |> Enum.at(tile)

          expected =
            case Map.fetch(region_of, tile) do
              # A wall tile has no region: its region column is uniform.
              :error -> 1.0 / r
              {:ok, ^region} -> if r == 1, do: 1.0, else: 0.95
              {:ok, _other} -> 0.05 / (r - 1)
            end

          assert_in_delta p, expected, 1.0e-12, "#{maze.id} tile #{tile} region #{region}"
        end

        # Every column of A is a distribution, the wall tiles' too.
        for tile <- 0..(n - 1), do: assert_in_delta(Enum.sum(column(bundle.a, tile)), 1.0, 1.0e-9)
      end
    end

    test "the engine's own packet on every open tile encodes to that tile's region" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        r = bundle.two_level.n_regions
        blanket = Fixture.blanket(maze)

        for tile <- Regions.open_tiles(maze) do
          {:ok, world} =
            Engine.start_link(
              maze: %{maze | start: tile},
              blanket: blanket,
              run_id: "t-index-#{System.unique_integer([:positive])}"
            )

          packet = Engine.current_observation(world)
          :ok = Engine.stop(world)

          vector = RegionObsAdapter.to_obs_vector(packet, bundle)
          assert length(vector) == 64 * r
          o = Enum.find_index(vector, &(&1 == 1.0))
          {base, region} = RegionObsAdapter.decode_index(o, r)
          s = Fixture.idx(maze, tile)

          assert region == bundle.two_level.region_of[s], "#{maze.id} #{inspect(tile)}"
          assert region == Regions.partition(maze)[tile]
          assert base == RegionObsAdapter.base_index(packet)

          # Of all outcomes with this base code, the true tile's column is largest at its
          # own region: a transposed or mis-ordered A fails here (64 != R).
          own = Enum.at(bundle.a, o) |> Enum.at(s)

          for other <- 0..(r - 1), other != region do
            assert own >
                     bundle.a |> Enum.at(RegionObsAdapter.obs_index(base, other, r)) |> Enum.at(s)
          end
        end
      end
    end

    test "the upper level's B puts 0.9 on the region's i-th neighbour for exit_i" do
      for maze <- Fixture.mazes() do
        upper = Fixture.bundle(maze).two_level.upper
        neighbours = Regions.neighbours(Regions.partition(maze))
        assert upper.neighbours == neighbours
        most = neighbours |> Map.values() |> Enum.map(&length/1) |> Enum.max()
        assert upper.actions == [:stay | Enum.take(TwoLevel.exit_actions(), most)]
        assert upper.policies == Enum.map(upper.actions, &[&1])

        for {region, near} <- neighbours do
          assert upper.exits[region] == Enum.take(TwoLevel.exit_actions(), length(near))

          for {exit, slot} <- Enum.with_index(Enum.take(TwoLevel.exit_actions(), most)) do
            col = column(upper.b[exit], region)
            assert_in_delta Enum.sum(col), 1.0, 1.0e-12

            case Enum.at(near, slot) do
              nil ->
                # No such neighbour: the slot stays.
                assert Enum.at(col, region) == 1.0

              to ->
                assert Enum.at(col, to) == 0.9
                assert_in_delta Enum.at(col, region), 0.1, 1.0e-12
            end
          end

          assert column(upper.b.stay, region) == M.one_hot(map_size(neighbours), region)
        end

        # A_U is the lower level's region likelihood.
        r = map_size(neighbours)

        for o <- 0..(r - 1), s <- 0..(r - 1) do
          expected =
            cond do
              r == 1 -> 1.0
              o == s -> 0.95
              true -> 0.05 / (r - 1)
            end

          assert_in_delta upper.a |> Enum.at(o) |> Enum.at(s), expected, 1.0e-15
        end
      end
    end
  end

  describe "the bundle" do
    test "B and D are for_maze's, C is the goal and hit part, and the bundle validates" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        flat = flat(maze)
        r = bundle.two_level.n_regions

        assert bundle.b == flat.b
        assert bundle.d == flat.d
        assert bundle.policies == flat.policies
        assert length(bundle.policies) == 64
        assert bundle.lookahead == 0
        assert bundle.softmax_temperature == 1.0
        assert bundle.inference_path == :marginal_message_passing
        assert bundle.e == nil

        # The upper level: temperature 1 too, plans one step deep, looking ahead over the
        # whole region map, and it starts in the start's region.
        upper = bundle.two_level.upper
        assert upper.softmax_temperature == 1.0
        assert upper.horizon == 1
        assert upper.lookahead == r
        assert upper.inference_path == :marginal_message_passing
        assert Enum.all?(upper.policies, &(length(&1) == 1))
        assert upper.d == M.one_hot(r, bundle.two_level.start_region)

        assert bundle.two_level.goal_region ==
                 bundle.two_level.region_of[Fixture.idx(maze, maze.goal)]

        assert bundle.dims.n_obs == 64 * r
        assert RegionObsAdapter.n_obs(bundle) == 64 * r
        assert BundleValidator.validate_runnable(bundle) == :ok
        assert TwoLevel.two_level?(bundle)
        refute TwoLevel.two_level?(flat)

        # exp(C) sums to R: ln p0(base) once per region outcome. With ln m it is normalised.
        assert_in_delta bundle.c |> Enum.map(&:math.exp/1) |> Enum.sum(), r * 1.0, 1.0e-9
        m = TwoLevel.uniform_message(r)
        composed = TwoLevel.compose_c(bundle.c, m, r)
        assert_in_delta composed |> Enum.map(&:math.exp/1) |> Enum.sum(), 1.0, 1.0e-9

        # The goal bit is preferred by the model's strength, whatever the region.
        goal = RegionObsAdapter.obs_index(2, 0, r)
        plain = RegionObsAdapter.obs_index(0, 0, r)
        assert_in_delta Enum.at(bundle.c, goal) - Enum.at(bundle.c, plain), 4.0, 1.0e-9
      end
    end

    test "preference_strength sets the lower goal logit and the upper level's C" do
      maze = Worlds.corridor_turns()
      strong = Fixture.bundle(maze, preference_strength: 2.0)
      r = strong.two_level.n_regions
      goal_region = strong.two_level.goal_region
      c_u = strong.two_level.upper.c
      other = Enum.find(0..(r - 1), &(&1 != goal_region))

      assert_in_delta Enum.at(c_u, goal_region) - Enum.at(c_u, other), 2.0, 1.0e-9

      assert_in_delta Enum.at(strong.c, RegionObsAdapter.obs_index(2, 0, r)) -
                        Enum.at(strong.c, RegionObsAdapter.obs_index(0, 0, r)),
                      2.0,
                      1.0e-9
    end

    test "one region (tiny_open_goal): m = 1, A_U = 1, only :stay" do
      bundle = Fixture.bundle(Worlds.tiny_open_goal())
      assert bundle.two_level.n_regions == 1
      assert bundle.two_level.upper.a == [[1.0]]
      assert bundle.two_level.upper.actions == [:stay]
      assert bundle.dims.n_obs == 64
      step = TwoLevel.upper_step(bundle.two_level.upper, [1.0])
      assert step.message == [1.0]
      assert step.policy_posterior == [1.0]
    end

    test "a stored lookahead is ignored; the size limit is checked before A is built" do
      maze = Worlds.corridor_turns()
      assert Fixture.bundle(maze, lookahead: 30).lookahead == 0

      # A 21 x 21 open grid: 441 tiles in 147 regions would give 64 x 147 x 441 entries.
      n = 21 * 21
      regions = Map.new(0..(n - 1), &{&1, div(&1, 3)})

      {us, _} =
        :timer.tc(fn ->
          assert_raise ArgumentError, ~r/4148928 entries.*the most is 1000000/, fn ->
            TwoLevel.build(
              width: 21,
              height: 21,
              start_idx: 0,
              goal_idx: n - 1,
              walls: [],
              blanket: Blanket.with_region_channel(Blanket.maze_default(), 147),
              regions: regions
            )
          end
        end)

      assert us < 2_000_000
    end

    test "what the model does not cover is refused with a sentence" do
      maze = Worlds.corridor_turns()
      base = Fixture.opts(maze)
      n_obs = 640

      for {extra, pattern} <- [
            {[cue_task: %{cue_idx: 6, arms: [7, 8]}], ~r/:cue_task/},
            {[c_preference_override: List.duplicate(0.0, n_obs)], ~r/:c_preference_override/},
            {[precision_vector: List.duplicate(1.0, n_obs)], ~r/:precision_vector/},
            {[learning_enabled: true], ~r/:learning_enabled/},
            {[d_prior: :uniform], ~r/:d_prior/},
            {[habit_prior: List.duplicate(1.0, 64)], ~r/:habit_prior/},
            {[blanket: Blanket.maze_default()], ~r/:region observation channel/},
            {[
               blanket:
                 Blanket.with_action_vocabulary(Fixture.blanket(maze), [:move_east, :move_west])
             ], ~r/all four moves/},
            {[start_idx: 0], ~r/start_idx 0 is not an open tile/},
            {[regions: Map.delete(Fixture.regions(maze), 6)], ~r/every open tile/},
            {[regions: Map.new(Fixture.regions(maze), fn {t, r} -> {t, r + 1} end)], ~r/0\.\.n-1/}
          ] do
        assert_raise ArgumentError, pattern, fn -> TwoLevel.build(Keyword.merge(base, extra)) end
      end
    end

    test "the last tile of a row is not next to the first tile of the next (ported from #322)" do
      # 3 x 2, open tiles 2 (end of row 0) and 3 (start of row 1): they do not touch.
      bundle =
        TwoLevel.build(
          width: 3,
          height: 2,
          start_idx: 2,
          goal_idx: 3,
          walls: [0, 1, 4, 5],
          blanket: Blanket.with_region_channel(Blanket.maze_default(), 2),
          regions: %{2 => 0, 3 => 1}
        )

      assert bundle.two_level.upper.neighbours == %{0 => [], 1 => []}
      assert bundle.two_level.upper.actions == [:stay]
    end

    test "a wall between two regions keeps them apart; open neighbours across a border touch (ported from #322)" do
      blanket = Blanket.with_region_channel(Blanket.maze_default(), 2)
      base = [width: 3, height: 1, start_idx: 0, blanket: blanket]

      apart = TwoLevel.build(base ++ [goal_idx: 2, walls: [1], regions: %{0 => 0, 2 => 1}])
      assert apart.two_level.upper.neighbours == %{0 => [], 1 => []}

      touching = TwoLevel.build(base ++ [goal_idx: 1, walls: [2], regions: %{0 => 0, 1 => 1}])
      assert touching.two_level.upper.neighbours == %{0 => [1], 1 => [0]}
    end
  end

  describe "the adapter" do
    test "a packet without :region is an error, never region 0" do
      maze = Worlds.corridor_turns()
      bundle = Fixture.bundle(maze)

      {:ok, world} =
        Engine.start_link(
          maze: maze,
          blanket: Blanket.maze_default(),
          run_id: "no-region-#{System.unique_integer([:positive])}"
        )

      packet = Engine.current_observation(world)
      :ok = Engine.stop(world)

      assert_raise ArgumentError, ~r/no :region channel/, fn ->
        RegionObsAdapter.to_obs_vector(packet, bundle)
      end

      assert_raise ArgumentError, ~r/not one of the model's 3 regions/, fn ->
        RegionObsAdapter.to_obs_vector(
          %{packet | channels: Map.put(packet.channels, :region, 7)},
          bundle
        )
      end
    end

    test "the index and its inverse; cue and start bits do not change the code" do
      for r <- [1, 3, 18], base <- [0, 1, 2, 63], region <- 0..(r - 1) do
        o = RegionObsAdapter.obs_index(base, region, r)
        assert o == base * r + region
        assert RegionObsAdapter.decode_index(o, r) == {base, region}
      end

      maze = Worlds.corridor_turns()
      bundle = Fixture.bundle(maze)

      {:ok, world} =
        Engine.start_link(
          maze: maze,
          blanket: Fixture.blanket(maze),
          run_id: "bits-#{System.unique_integer([:positive])}"
        )

      start = Engine.current_observation(world)

      {:ok, moved} =
        Engine.apply_action(world, %ActionPacket{t: 0, action: :move_east, agent_id: "x"})

      :ok = Engine.stop(world)

      # The start tile shows `tile: :start` and a goal cue; neither is in the code.
      assert start.channels.tile == :start
      bare = %{start | channels: %{start.channels | tile: :empty, goal_cue: :unknown}}

      assert RegionObsAdapter.to_obs_vector(start, bundle) ==
               RegionObsAdapter.to_obs_vector(bare, bundle)

      assert moved.channels.region == start.channels.region
    end
  end
end
