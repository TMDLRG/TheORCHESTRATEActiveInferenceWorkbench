defmodule WorldPlane.ObservationEncoder do
  @moduledoc """
  Converts world state into a blanket-compliant `SharedContracts.ObservationPacket`.

  The encoder is the *only* module allowed to project world state into the
  observation packet. It reads from `WorldPlane.Maze` and the current run
  state, and writes only channels allowed by the blanket.

  The optional channel `:region` reports the region the agent stands in, an integer
  id of `WorldPlane.Regions.partition/2` (think of coloured floors). Only a blanket
  that asks for it gets it; the two-level example agent (L5) does.
  """

  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorldPlane.{Maze, Regions}

  @supported_channels [
    :wall_north,
    :wall_south,
    :wall_east,
    :wall_west,
    :goal_cue,
    :tile,
    :wall_hit,
    :region
  ]

  @doc "Observation channels this encoder can produce for maze worlds."
  @spec supported_channels() :: [atom()]
  def supported_channels, do: @supported_channels

  @spec encode(map(), Blanket.t()) :: ObservationPacket.t()
  def encode(
        %{maze: maze, pos: pos, t: t, run_id: run_id, terminal?: terminal?} = state,
        %Blanket{} = blanket
      ) do
    blocked? = Map.get(state, :last_action_blocked?, false)

    channels =
      Enum.reduce(blanket.observation_channels, %{}, fn
        :region, acc ->
          Map.put(acc, :region, region(state, maze, pos))

        ch, acc ->
          Map.put(acc, ch, channel_value(ch, maze, pos, blocked?, {run_id, t}))
      end)

    ObservationPacket.new(%{
      t: t,
      channels: channels,
      world_run_id: run_id,
      terminal?: terminal?,
      blanket: blanket
    })
  end

  # The region of the tile the agent stands on. The engine passes its partition along
  # (`:regions`); without one it is computed here, from the walls alone.
  defp region(state, maze, pos) do
    regions = Map.get(state, :regions) || Regions.partition(maze)
    Map.fetch!(regions, pos)
  end

  # A cue maze shows nothing about the goal except on its cue tile.
  defp channel_value(:goal_cue, %{cue_tile: tile} = maze, pos, _blocked?, _seed)
       when tile != nil do
    cond do
      Maze.goal?(maze, pos) -> :here
      cue = Maze.cue_at(maze, pos) -> cue
      true -> :unknown
    end
  end

  defp channel_value(:goal_cue, maze, pos, _blocked?, seed),
    do: Maze.noisy_goal_bearing(maze, pos, seed)

  defp channel_value(ch, maze, pos, blocked?, _seed), do: channel_value(ch, maze, pos, blocked?)

  defp channel_value(:wall_north, maze, pos, _blocked?), do: Maze.wall?(maze, pos, :north)
  defp channel_value(:wall_south, maze, pos, _blocked?), do: Maze.wall?(maze, pos, :south)
  defp channel_value(:wall_east, maze, pos, _blocked?), do: Maze.wall?(maze, pos, :east)
  defp channel_value(:wall_west, maze, pos, _blocked?), do: Maze.wall?(maze, pos, :west)
  defp channel_value(:tile, maze, pos, _blocked?), do: Maze.tile_at(maze, pos)
  defp channel_value(:wall_hit, _maze, _pos, blocked?), do: if(blocked?, do: :hit, else: :clear)

  defp channel_value(other, _maze, _pos, _blocked?) do
    raise ArgumentError, "unknown observation channel: #{inspect(other)}"
  end
end
