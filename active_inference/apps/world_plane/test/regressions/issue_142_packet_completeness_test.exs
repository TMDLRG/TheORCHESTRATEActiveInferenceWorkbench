defmodule WorldPlane.Regressions.Issue142PacketCompletenessTest do
  @moduledoc """
  #142 note: `ObservationPacket.new/1` accepts a packet that carries only some of
  its blanket's channels (the rule is documented in its moduledoc), so the
  guarantee that agents see every declared channel rests on the worlds. Every
  shipped world encoder emits exactly the channels its blanket declares.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [142]

  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorldPlane.{ObservationEncoder, Regions, Worlds}
  alias WorldPlane.Worlds.{BirdMeadow, BirdsongCallResponse}

  defp keys(%ObservationPacket{channels: channels}), do: channels |> Map.keys() |> Enum.sort()

  defp maze_packet(maze, blanket) do
    ObservationEncoder.encode(
      %{maze: maze, pos: maze.start, t: 0, run_id: "r-142", terminal?: false},
      blanket
    )
  end

  test "the maze encoder emits every channel of the blanket, for every shipped maze" do
    blanket = Blanket.maze_default()

    for maze <- Worlds.all() do
      assert keys(maze_packet(maze, blanket)) == Enum.sort(blanket.observation_channels),
             "#{maze.id}"

      # ...also with the optional region channel, and with a blanket that leaves walls out.
      n_regions = maze |> Regions.partition() |> Map.values() |> Enum.uniq() |> length()
      with_region = Blanket.with_region_channel(blanket, n_regions)
      assert keys(maze_packet(maze, with_region)) == Enum.sort(with_region.observation_channels)

      no_walls = Blanket.with_observation_channels(blanket, [:goal_cue, :tile, :wall_hit])
      assert keys(maze_packet(maze, no_walls)) == [:goal_cue, :tile, :wall_hit]
    end
  end

  test "the bird meadow emits every channel of its blanket" do
    {:ok, meadow} = BirdMeadow.start_link(width: 6, height: 6)
    :ok = BirdMeadow.add_bird(meadow, "alice", {1, 1})
    :ok = BirdMeadow.add_bird(meadow, "bob", {4, 4})
    {:ok, packet} = BirdMeadow.observe(meadow, "alice")
    GenServer.stop(meadow)

    assert keys(packet) == Enum.sort(Blanket.meadow_default().observation_channels)
  end

  test "the birdsong world emits every channel of its blanket" do
    {:ok, world} = BirdsongCallResponse.start_link(motifs: [:a, :b])
    packet = BirdsongCallResponse.current_observation(world)
    GenServer.stop(world)

    assert keys(packet) == Enum.sort(Blanket.birdsong_default().observation_channels)
  end

  test "the documented rule: new/1 takes a subset of declared channels, never an undeclared one" do
    blanket = Blanket.maze_default()
    base = %{t: 0, world_run_id: "r", terminal?: false, blanket: blanket}

    assert %ObservationPacket{} = ObservationPacket.new(Map.put(base, :channels, %{tile: :start}))

    assert_raise ArgumentError, ~r/not exposed by the blanket/, fn ->
      ObservationPacket.new(Map.put(base, :channels, %{tile: :start, region: 0}))
    end

    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(ObservationPacket)
    assert doc =~ "a world sends every channel its blanket declares"
  end
end
