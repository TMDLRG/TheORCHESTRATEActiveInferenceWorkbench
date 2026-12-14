defmodule AgentPlane.Regressions.Issue52MazeBlanketTest do
  use ExUnit.Case, async: true
  @moduletag issue: [52]

  alias AgentPlane.{BundleBuilder, ObsAdapter}
  alias SharedContracts.Blanket
  alias WorldPlane.{Engine, Maze, ObservationEncoder, Worlds}

  defp bundle_for(maze, blanket) do
    walls =
      for {{c, r}, :wall} <- maze.grid, do: r * maze.width + c

    BundleBuilder.for_maze(
      width: maze.width,
      height: maze.height,
      start_idx: elem(maze.start, 1) * maze.width + elem(maze.start, 0),
      goal_idx: elem(maze.goal, 1) * maze.width + elem(maze.goal, 0),
      walls: walls,
      blanket: blanket,
      horizon: 2,
      policy_depth: 1,
      action_selection: :argmax
    )
  end

  defp packet(maze, blanket, pos, blocked?) do
    ObservationEncoder.encode(
      %{
        maze: maze,
        pos: pos,
        t: 0,
        run_id: "r",
        terminal?: false,
        last_action_blocked?: blocked?
      },
      blanket
    )
  end

  defp no_hit_blanket do
    d = Blanket.maze_default()
    Blanket.with_observation_channels(d, List.delete(d.observation_channels, :wall_hit))
  end

  defp col(a, o, s), do: a |> Enum.at(o) |> Enum.at(s)

  defp idx(maze, {c, r}), do: r * maze.width + c

  defp open_tiles(maze), do: for({{c, r}, t} <- maze.grid, t != :wall, do: {c, r})

  test "default blanket has no :wall_hit: A puts no mass on hit observations and C has no hit penalty" do
    maze = Worlds.fetch(:corridor_turns)
    blanket = no_hit_blanket()
    refute :wall_hit in blanket.observation_channels
    b = bundle_for(maze, blanket)

    for o <- 0..639, rem(div(o, 10), 2) == 1, s <- 0..(maze.width * maze.height - 1) do
      assert col(b.a, o, s) == 0.0
    end

    # C of a hit obs equals C of the matching clear obs (no penalty for an unobservable channel)
    for o <- 0..639, rem(div(o, 10), 2) == 1 do
      assert_in_delta Enum.at(b.c, o), Enum.at(b.c, o - 10), 1.0e-9
    end
  end

  test "with :wall_hit exposed the hit channel is modelled and penalised" do
    maze = Worlds.fetch(:corridor_turns)
    blanket = Blanket.maze_default()
    assert :wall_hit in blanket.observation_channels
    b = bundle_for(maze, blanket)
    assert Enum.at(b.c, 10) < Enum.at(b.c, 0)
    assert Enum.any?(0..(maze.width * maze.height - 1), fn s -> col(b.a, 10, s) > 0.0 end)
  end

  test "dropping :wall_west does not make the true start state less likely than a wrong one (was 22x)" do
    for maze <- Worlds.all() do
      default = no_hit_blanket()

      blanket =
        Blanket.with_observation_channels(
          default,
          List.delete(default.observation_channels, :wall_west)
        )

      b = bundle_for(maze, blanket)
      obs = ObsAdapter.to_obs_vector(packet(maze, blanket, maze.start, false))
      o = Enum.find_index(obs, &(&1 == 1.0))
      true_s = idx(maze, maze.start)
      best = 0..(maze.width * maze.height - 1) |> Enum.map(&col(b.a, o, &1)) |> Enum.max()

      assert col(b.a, o, true_s) >= 0.99 * best,
             "#{maze.id}: true start A=#{col(b.a, o, true_s)} vs best #{best}"
    end
  end

  test "encoder/A consistency over every reachable state, for several blankets" do
    default = no_hit_blanket()

    blankets = [
      default,
      Blanket.maze_default(),
      Blanket.with_observation_channels(
        default,
        List.delete(default.observation_channels, :wall_west)
      ),
      Blanket.with_observation_channels(default, [:wall_north, :wall_south, :goal_cue])
    ]

    for maze <- Worlds.all(), blanket <- blankets do
      b = bundle_for(maze, blanket)
      ns = maze.width * maze.height

      for pos <- open_tiles(maze), blocked? <- [false, true] do
        # A move can only be blocked on a tile that has a wall beside it.
        beside_wall? =
          Enum.any?([:north, :south, :east, :west], &(Maze.wall?(maze, pos, &1) == :wall))

        blocked? = blocked? and beside_wall? and :wall_hit in blanket.observation_channels
        obs = ObsAdapter.to_obs_vector(packet(maze, blanket, pos, blocked?))
        o = Enum.find_index(obs, &(&1 == 1.0))
        lik = col(b.a, o, idx(maze, pos))
        best = 0..(ns - 1) |> Enum.map(&col(b.a, o, &1)) |> Enum.max()

        assert lik > 0.0 and lik >= 0.25 * best,
               "#{maze.id} #{inspect(blanket.observation_channels)} pos=#{inspect(pos)} A=#{lik} best=#{best}"
      end
    end
  end

  test "engine-driven episode: blocked step observation is consistent with A (real world probe)" do
    maze = Worlds.fetch(:tiny_open_goal)
    blanket = Blanket.maze_default()

    {:ok, pid} =
      Engine.start_link(
        maze: maze,
        blanket: blanket,
        run_id: "i52-#{System.unique_integer([:positive])}"
      )

    b = bundle_for(maze, blanket)

    {:ok, obs} =
      Engine.apply_action(pid, %SharedContracts.ActionPacket{
        t: 0,
        action: :move_north,
        agent_id: "x"
      })

    assert obs.channels.wall_hit == :hit
    o = obs |> ObsAdapter.to_obs_vector() |> Enum.find_index(&(&1 == 1.0))
    assert col(b.a, o, idx(maze, maze.start)) > 0.0
    _ = Maze
  end

  describe "full observation (goal_cue direction and tile start)" do
    test "the adapter keeps goal_cue direction and tile start/empty" do
      maze = Worlds.fetch(:corridor_turns)
      blanket = no_hit_blanket()

      idx = fn pos ->
        packet(maze, blanket, pos, false)
        |> ObsAdapter.to_obs_vector()
        |> Enum.find_index(&(&1 == 1.0))
      end

      assert ObsAdapter.n_obs() == 640
      # same wall layout, different cue direction
      assert idx.({1, 1}) != idx.({2, 1})
      # start vs empty
      refute Enum.at(ObsAdapter.cue_slots(), 0) == nil
      assert idx.(maze.start) != idx.({maze.start |> elem(0) |> Kernel.+(1), elem(maze.start, 1)})
    end

    test "no two states the world distinguishes by wall layout + cue + tile share an A column (shipped mazes)" do
      for maze <- Worlds.all(), blanket <- [no_hit_blanket()] do
        b = bundle_for(maze, blanket)
        ns = maze.width * maze.height

        sig = fn pos ->
          o =
            packet(maze, blanket, pos, false)
            |> ObsAdapter.to_obs_vector()
            |> Enum.find_index(&(&1 == 1.0))

          o
        end

        by_obs = maze |> open_tiles() |> Enum.group_by(sig)

        for {_o, tiles} <- by_obs, length(tiles) > 1 do
          # tiles that share an observation index MUST be the aliased ones the world
          # cannot tell apart (same walls, same cue, same tile identity)
          [t1 | rest] = tiles

          for t2 <- rest do
            assert Maze.goal_bearing(maze, t1) == Maze.goal_bearing(maze, t2)
            assert t1 == maze.start == (t2 == maze.start)
          end
        end

        # and A columns of states with different observation indices differ
        cols =
          for pos <- open_tiles(maze),
              into: %{},
              do: {pos, Enum.map(b.a, &Enum.at(&1, idx(maze, pos)))}

        for {p1, c1} <- cols, {p2, c2} <- cols, p1 < p2, sig.(p1) != sig.(p2) do
          refute c1 == c2
        end

        _ = ns
      end
    end

    test "the builder's cue model is the world's goal_bearing (pinned)" do
      for maze <- Worlds.all() do
        blanket = no_hit_blanket()
        b = bundle_for(maze, blanket)

        for pos <- open_tiles(maze), pos != maze.goal do
          # the most likely cue slot of the A column, marginalised over everything else
          s = idx(maze, pos)

          by_cue =
            for o <- 0..639, reduce: %{} do
              acc ->
                slot = Enum.at(ObsAdapter.cue_slots(), div(rem(o, 10), 2))
                Map.update(acc, slot, col(b.a, o, s), &(&1 + col(b.a, o, s)))
            end

          {best, _} = Enum.max_by(by_cue, fn {_k, v} -> v end)
          expected = Maze.goal_bearing(maze, pos)
          assert best == expected, "#{maze.id} #{inspect(pos)}: model #{best}, world #{expected}"
        end
      end
    end
  end
end
