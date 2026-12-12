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

  describe "#66 frog_pond (documented limit)" do
    test "its channels are position functions: description says fusion/aliasing, not conflict" do
      pond = Worlds.frog_pond()
      assert pond.description =~ "not conflicting cues"
      cues = for pos <- open_tiles(pond), pos != pond.goal, do: Maze.goal_bearing(pond, pos)
      assert Enum.uniq(cues) == [:east]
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
          Process.sleep(:infinity)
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
