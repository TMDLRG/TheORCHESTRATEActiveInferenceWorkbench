defmodule AgentPlane.Regressions.Issue142Test do
  @moduledoc "#142: adapters fabricated observations for missing channels; KL/entropy accepted non-distributions."
  use ExUnit.Case, async: true

  alias AgentPlane.{BirdsongObsAdapter, MeadowObsAdapter}
  alias AgentPlane.Skills.{KLDivergence, ShannonEntropy}
  alias SharedContracts.{Blanket, ObservationPacket}

  @moduletag issue: [142]

  defp packet(channels) do
    # Build the struct directly: the blanket check is about channel NAMES, not completeness.
    %ObservationPacket{t: 0, channels: channels, world_run_id: "x", terminal?: false}
  end

  test "Meadow: empty / partial / string-keyed channels are rejected" do
    for bad <- [%{}, %{hearing_amp: :loud}, %{"wall_sig" => :open, "hearing_amp" => :loud}] do
      assert_raise ArgumentError, ~r/missing observation channel/, fn ->
        MeadowObsAdapter.to_obs_vector(packet(bad))
      end
    end
  end

  test "Meadow: a complete packet still encodes" do
    ch = %{
      wall_sig: :open,
      hearing_amp: :loud,
      hearing_token: :t1,
      hearing_bearing: :east,
      self_sang_token: :none
    }

    assert length(MeadowObsAdapter.to_obs_vector(packet(ch))) == MeadowObsAdapter.n_obs()
    _ = Blanket
  end

  test "Birdsong: empty / string-keyed channels are rejected" do
    for bad <- [%{}, %{"heard_motif" => :silence}] do
      assert_raise ArgumentError, ~r/missing observation channel/, fn ->
        BirdsongObsAdapter.to_obs_vector(packet(bad))
      end
    end
  end

  test "KL and entropy reject non-distributions and unequal lengths" do
    assert {:error, _} = KLDivergence.run(%{q: [0.5, 0.5], p: [0.5, 0.6]}, %{})
    assert {:error, _} = KLDivergence.run(%{q: [0.5, 0.5], p: [1.0]}, %{})
    assert {:error, _} = ShannonEntropy.run(%{p: [2.0]}, %{})
    assert {:error, _} = ShannonEntropy.run(%{p: [1.5, -0.5]}, %{})
    assert {:ok, %{kl: kl}} = KLDivergence.run(%{q: [0.5, 0.5], p: [0.5, 0.5]}, %{})
    assert_in_delta kl, 0.0, 1.0e-12
    assert {:ok, %{entropy: h}} = ShannonEntropy.run(%{p: [0.5, 0.5]}, %{})
    assert_in_delta h, :math.log(2), 1.0e-9
  end
end
