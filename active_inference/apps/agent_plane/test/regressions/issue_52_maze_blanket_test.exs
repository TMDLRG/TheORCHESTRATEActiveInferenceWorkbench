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

    for o <- 0..63, rem(o, 2) == 1, s <- 0..(maze.width * maze.height - 1) do
      assert col(b.a, o, s) == 0.0
    end

    # C of a hit obs equals C of the matching clear obs (no penalty for an unobservable channel)
    for o <- 0..63, rem(o, 2) == 1 do
      assert_in_delta Enum.at(b.c, o), Enum.at(b.c, o - 1), 1.0e-9
    end
  end

  test "with :wall_hit exposed the hit channel is modelled and penalised" do
    maze = Worlds.fetch(:corridor_turns)
    blanket = Blanket.maze_default()
    assert :wall_hit in blanket.observation_channels
    b = bundle_for(maze, blanket)
    assert Enum.at(b.c, 1) < Enum.at(b.c, 0)
    assert Enum.any?(0..(maze.width * maze.height - 1), fn s -> col(b.a, 1, s) > 0.0 end)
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
        blocked? = blocked? and :wall_hit in blanket.observation_channels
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
end
