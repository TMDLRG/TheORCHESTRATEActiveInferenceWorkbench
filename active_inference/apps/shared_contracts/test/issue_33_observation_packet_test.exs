defmodule SharedContracts.Issue33ObservationPacketTest do
  @moduledoc "#33: the packet accepted out-of-alphabet values, negative t and a non-boolean terminal?."
  use ExUnit.Case, async: true

  alias SharedContracts.{Blanket, ObservationPacket}

  @moduletag issue: [33]

  defp packet(overrides) do
    ObservationPacket.new(
      Map.merge(
        %{
          t: 0,
          channels: %{wall_north: :open},
          world_run_id: "r",
          terminal?: false,
          blanket: Blanket.maze_default()
        },
        overrides
      )
    )
  end

  test "a valid packet passes" do
    assert %ObservationPacket{t: 0} = packet(%{})
  end

  test "values outside the channel's alphabet are a blanket violation" do
    assert_raise ArgumentError, ~r/blanket violation/, fn ->
      packet(%{channels: %{wall_north: :banana}})
    end
  end

  test "t and terminal? are typed" do
    assert_raise ArgumentError, ~r/non-negative/, fn -> packet(%{t: -3}) end
    assert_raise ArgumentError, ~r/boolean/, fn -> packet(%{terminal?: :maybe}) end
  end

  test "a channel without a spec is unconstrained; int and scalar specs are enforced" do
    blanket = %Blanket{
      observation_channels: [:free, :code, :level],
      action_vocabulary: [:a],
      channel_specs: %{
        code: %{kind: :categorical, values: {:int, 4}},
        level: %{kind: :scalar, values: nil}
      }
    }

    assert packet(%{blanket: blanket, channels: %{free: {:any, 1}, code: 3, level: 0.5}})

    assert_raise ArgumentError, fn -> packet(%{blanket: blanket, channels: %{code: 4}}) end
    assert_raise ArgumentError, fn -> packet(%{blanket: blanket, channels: %{level: :x}}) end
  end
end
