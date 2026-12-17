defmodule AgentPlane.MeadowHeardObsAdapterTest do
  use ExUnit.Case, async: true

  alias AgentPlane.MeadowHeardObsAdapter, as: Heard
  alias SharedContracts.{Blanket, ObservationPacket}

  defp packet(channels) do
    ObservationPacket.new(%{
      t: 0,
      channels: Map.merge(%{wall_sig: :open, self_sang_token: :none}, channels),
      world_run_id: "heard",
      terminal?: false,
      blanket: Blanket.meadow_default()
    })
  end

  test "49 outcomes that round-trip through their index" do
    assert Heard.n_obs() == 49
    assert length(Enum.uniq(Heard.outcomes())) == 49

    for {amp, token, bearing} = outcome <- Heard.outcomes() do
      assert Heard.decode_index(Heard.obs_index(amp, token, bearing)) == outcome
    end
  end

  test "encodes what is heard as a one-hot vector" do
    heard = %{hearing_amp: :soft, hearing_token: :t2, hearing_bearing: :west}
    vector = Heard.to_obs_vector(packet(heard))

    assert length(vector) == 49
    assert Enum.sum(vector) == 1.0
    assert Enum.at(vector, Heard.obs_index(:soft, :t2, :west)) == 1.0
  end

  test "raises on a triple the meadow cannot produce, and on a missing channel" do
    assert_raise ArgumentError, ~r/unsupported/, fn -> Heard.obs_index(:silence, :t1, :east) end

    heard = packet(%{hearing_amp: :soft, hearing_token: :t2})
    # `Map.take/2` keeps the type checker from rejecting the deliberately broken packet.
    broken = Map.put(heard, :channels, Map.take(heard.channels, [:hearing_amp]))
    assert_raise ArgumentError, ~r/missing/, fn -> Heard.to_obs_vector(broken) end
  end
end
