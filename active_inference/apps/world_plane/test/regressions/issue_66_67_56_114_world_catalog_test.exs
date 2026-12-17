defmodule WorldPlane.Regressions.WorldCatalogTest do
  use ExUnit.Case, async: true
  @moduletag issue: [56, 65, 66, 67, 114]

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Maze, Meadows, WorldRegistry, Worlds}
  alias WorldPlane.Worlds.BirdMeadow
  alias WorldPlane.Worlds.BirdMeadow.HearingModel

  defp open_tiles(maze), do: for({pos, t} <- maze.grid, t != :wall, do: pos)

  defp neighbour({c, r}, :north), do: {c, r - 1}
  defp neighbour({c, r}, :south), do: {c, r + 1}
  defp neighbour({c, r}, :east), do: {c + 1, r}
  defp neighbour({c, r}, :west), do: {c - 1, r}

  defp dist({a, b}, {c, d}), do: abs(a - c) + abs(b - d)

  describe "#67 goal_bearing" do
    test "never points into a wall and always reduces Manhattan distance (every shipped maze)" do
      for maze <- Worlds.all(), pos <- open_tiles(maze) do
        case Maze.goal_bearing(maze, pos) do
          :here ->
            assert pos == maze.goal

          :unknown ->
            # a Manhattan local minimum: every distance-reducing neighbour is a wall
            for dir <- [:north, :south, :east, :west],
                dist(neighbour(pos, dir), maze.goal) < dist(pos, maze.goal) do
              assert Maze.tile_at(maze, neighbour(pos, dir)) == :wall
            end

          dir ->
            nxt = neighbour(pos, dir)

            assert Maze.tile_at(maze, nxt) != :wall,
                   "#{maze.id} #{inspect(pos)} -> #{dir} is a wall"

            assert dist(nxt, maze.goal) < dist(pos, maze.goal)
        end
      end
    end

    test "the deceptive fixture's description no longer claims a greedy trap" do
      refute Worlds.deceptive_dead_end().description =~ "Greedy descent fails"
    end
  end

  describe "#56 catalog geometry" do
    test "names carry the real dimensions and the corridor has one turn" do
      for maze <- Worlds.all() do
        [_, w, h] = Regex.run(~r/\((\d+)[×x](\d+)\)/u, maze.name)

        assert {String.to_integer(w), String.to_integer(h)} == {maze.width, maze.height},
               maze.name
      end

      assert Worlds.corridor_turns().description =~ "one turn"
    end

    test "every pair of tiles in the 4x4 meadow is mutually audible with its catalog d_max" do
      spec = Meadows.fetch(:bird_meadow_4x4)
      tiles = for c <- 0..(spec.width - 1), r <- 0..(spec.height - 1), do: {c, r}

      for a <- tiles, b <- tiles, a != b do
        assert HearingModel.attenuate(HearingModel.distance(a, b), spec.d_max) > 0.0,
               "#{inspect(a)} <-> #{inspect(b)} silent"
      end
    end

    test "opposite corners really hear each other in a booted 4x4 meadow" do
      {:ok, pid} = Meadows.start(:bird_meadow_4x4)
      :ok = BirdMeadow.add_bird(pid, "a", {0, 0})
      :ok = BirdMeadow.add_bird(pid, "b", {3, 3})
      bk = Blanket.meadow_default()

      {:ok, obs} =
        BirdMeadow.multi_step(pid, %{
          "a" => ActionPacket.new(%{t: 0, action: :sing_t1, agent_id: "a", blanket: bk}),
          "b" => ActionPacket.new(%{t: 0, action: :stay, agent_id: "b", blanket: bk})
        })

      assert obs["b"].channels.hearing_amp != :silence
      assert obs["b"].channels.hearing_token == :t1
    end
  end

  describe "#66 frog_pond: a noisy cue that can conflict" do
    test "the cue is wrong about 25% of the time, deterministically, only off the goal" do
      pond = Worlds.frog_pond()
      assert pond.cue_noise == 0.25
      interior = for pos <- open_tiles(pond), pos != pond.goal, pos != pond.start, do: pos

      cues =
        for run <- 1..40, t <- 0..9, pos <- interior do
          {pos, WorldPlane.Maze.noisy_goal_bearing(pond, pos, {"run-#{run}", t})}
        end

      wrong = Enum.count(cues, fn {pos, c} -> c != Maze.goal_bearing(pond, pos) end)
      rate = wrong / length(cues)
      assert rate > 0.15 and rate < 0.35, "wrong-cue rate #{rate}"

      # deterministic: same seed, same cue
      assert WorldPlane.Maze.noisy_goal_bearing(pond, hd(interior), {"r", 3}) ==
               WorldPlane.Maze.noisy_goal_bearing(pond, hd(interior), {"r", 3})

      # never corrupted on the goal tile
      assert WorldPlane.Maze.noisy_goal_bearing(pond, pond.goal, {"r", 1}) == :here
    end

    test "mazes without noise are untouched; the cue channel carries the noise into packets" do
      m = Worlds.corridor_turns()
      assert m.cue_noise == 0.0

      for pos <- open_tiles(m), t <- 0..5 do
        assert WorldPlane.Maze.noisy_goal_bearing(m, pos, {"x", t}) == Maze.goal_bearing(m, pos)
      end

      pond = Worlds.frog_pond()
      blanket = Blanket.maze_default()

      packets =
        for t <- 0..30 do
          WorldPlane.ObservationEncoder.encode(
            %{maze: pond, pos: {1, 1}, t: t, run_id: "frog", terminal?: false},
            blanket
          )
        end

      assert Enum.any?(packets, &(&1.channels.goal_cue == :east))

      assert Enum.any?(packets, &(&1.channels.goal_cue != :east)),
             "no packet ever showed a conflicting cue"

      # the tile channel never conflicts: it stays exact
      assert Enum.all?(packets, &(&1.channels.tile == :empty))
    end

    # Issue #321: with the goal at the end of a corridor the true cue was :east wherever
    # the agent could be, so the channel carried no information about the state.
    test "#321 the cue depends on the tile, and separates tiles that look the same" do
      pond = Worlds.frog_pond()
      reachable = reachable(pond)
      assert length(reachable) >= 4

      bearings = Map.new(reachable, &{&1, Maze.goal_bearing(pond, &1)})
      assert bearings |> Map.values() |> Enum.uniq() |> length() == 4

      walls = fn pos -> for d <- [:north, :east, :south, :west], do: Maze.wall?(pond, pos, d) end

      aliases =
        for a <- reachable, b <- reachable, a < b, walls.(a) == walls.(b), do: {a, b}

      assert aliases != [], "aliasing is kept: some tiles share their walls"
      assert Enum.any?(aliases, fn {a, b} -> bearings[a] != bearings[b] end)
    end

    # Tiles the agent can stand on before the run ends (it ends on the goal).
    defp reachable(maze), do: grow(maze, [maze.start], MapSet.new([maze.start]))

    defp grow(_maze, [], seen), do: MapSet.to_list(seen)

    defp grow(maze, [pos | rest], seen) do
      next =
        for d <- [:north, :south, :east, :west],
            Maze.wall?(maze, pos, d) == :open,
            n = neighbour(pos, d),
            n != maze.goal and n not in seen,
            do: n

      grow(maze, rest ++ next, MapSet.union(seen, MapSet.new(next)))
    end
  end

  describe "#114 WorldBehaviour dispatch" do
    defmodule MiniWorld do
      @behaviour WorldPlane.WorldBehaviour
      use Agent
      alias SharedContracts.{ObservationPacket}

      def id, do: :mini_world
      def name, do: "Mini"
      def blanket, do: Blanket.maze_default()
      def dims, do: %{n_obs: 64, n_states: 2}
      def boot(_opts), do: Agent.start_link(fn -> 0 end)

      def step(pid, %ActionPacket{}) do
        n = Agent.get_and_update(pid, fn n -> {n + 1, n + 1} end)

        {:ok,
         ObservationPacket.new(%{
           t: n,
           channels: %{},
           world_run_id: "mini",
           terminal?: n >= 2,
           blanket: %{blanket() | observation_channels: []}
         })}
      end

      def terminal?(pid), do: Agent.get(pid, & &1) >= 2
      def reset(pid), do: Agent.update(pid, fn _ -> 0 end)
      def stop(pid), do: Agent.stop(pid)
    end

    setup do
      Application.put_env(:world_plane, :behaviour_worlds, [MiniWorld])
      on_exit(fn -> Application.delete_env(:world_plane, :behaviour_worlds) end)
    end

    test "a minimal behaviour world is listed, described, booted, stepped and stopped via the registry" do
      assert :mini_world in WorldRegistry.all()
      assert WorldRegistry.name(:mini_world) == "Mini"
      assert WorldRegistry.dims(:mini_world) == %{n_obs: 64, n_states: 2}
      assert %Blanket{} = WorldRegistry.blanket(:mini_world)

      assert {:ok, pid} = WorldRegistry.boot(:mini_world)
      pkt = %ActionPacket{t: 0, action: :move_north, agent_id: "x"}
      refute WorldRegistry.terminal?(pid)
      assert {:ok, _} = WorldRegistry.step(pid, pkt)
      assert {:ok, _} = WorldRegistry.step(pid, pkt)
      assert WorldRegistry.terminal?(pid)
      assert :ok = WorldRegistry.reset(pid)
      refute WorldRegistry.terminal?(pid)
      assert :ok = WorldRegistry.stop(pid)
      refute Process.alive?(pid)
      assert {:error, :not_running} = WorldRegistry.step(pid, pkt)
    end

    test "killing the process that booted the world does not kill the world" do
      parent = self()

      {booter, mon} =
        spawn_monitor(fn ->
          {:ok, pid} = WorldRegistry.boot(:mini_world)
          send(parent, {:world, pid})
          # Hold on until killed (no Process.sleep in tests, #26).
          receive do: (:never_sent -> :ok)
        end)

      assert_receive {:world, pid}
      Process.exit(booter, :kill)
      assert_receive {:DOWN, ^mon, :process, ^booter, :killed}
      assert Process.alive?(pid)
      WorldRegistry.stop(pid)
    end

    test "built-in behaviour worlds resolve by id but are not listed" do
      assert WorldRegistry.behaviour_module(:bird_meadow) == BirdMeadow
      refute :bird_meadow in WorldRegistry.all()
    end
  end
end

defmodule WorldPlane.Regressions.Issue67DeceptiveTrapTest do
  use ExUnit.Case, async: true
  @moduletag issue: [67]

  alias WorldPlane.{Maze, Worlds}

  defp dist({a, b}, {c, d}), do: abs(a - c) + abs(b - d)
  defp open?(m, pos), do: Maze.tile_at(m, pos) != :wall
  defp neighbours({c, r}), do: [{c, r - 1}, {c, r + 1}, {c - 1, r}, {c + 1, r}]

  defp shortest(m) do
    bfs(m, [{m.start, [m.start]}], MapSet.new([m.start]))
  end

  defp bfs(_m, [], _seen), do: nil

  defp bfs(m, [{pos, path} | rest], seen) do
    if pos == m.goal do
      Enum.reverse(path)
    else
      next = for n <- neighbours(pos), open?(m, n), not MapSet.member?(seen, n), do: n
      seen = Enum.reduce(next, seen, &MapSet.put(&2, &1))
      bfs(m, rest ++ Enum.map(next, &{&1, [&1 | path]}), seen)
    end
  end

  test "greedy Manhattan descent from the start walks into a local minimum that is not the goal" do
    m = Worlds.deceptive_dead_end()

    trace =
      Stream.iterate(m.start, fn pos ->
        best =
          neighbours(pos)
          |> Enum.filter(&open?(m, &1))
          |> Enum.min_by(&dist(&1, m.goal))

        if dist(best, m.goal) < dist(pos, m.goal), do: best, else: pos
      end)
      |> Enum.take(12)

    stuck = List.last(trace)
    assert stuck != m.goal
    assert dist(stuck, m.goal) > 0

    # no neighbour of the stuck tile is closer to the goal
    refute Enum.any?(
             neighbours(stuck),
             &(open?(m, &1) and dist(&1, m.goal) < dist(stuck, m.goal))
           )
  end

  test "the shortest path starts by moving AWAY from the goal and avoids the pocket" do
    m = Worlds.deceptive_dead_end()
    [s0, s1 | _] = path = shortest(m)
    assert dist(s1, m.goal) > dist(s0, m.goal)
    refute {3, 3} in path
  end
end
