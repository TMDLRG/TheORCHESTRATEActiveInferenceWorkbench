defmodule AgentPlane.Regressions.MeadowOtherTiersUnchangedTest do
  @moduledoc """
  Adding the offset ConvergentBird must not change any other meadow bird. These
  are the policy posteriors at commit 3421b4e after one observation (its own
  song, medium, from the east) on a 4x4 meadow; Complex and Resonant at depth 1.
  `convergent_bearing/1` is the old ConvergentBird under its new name.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow}
  alias AgentPlane.Actions.{Perceive, Plan}
  alias SharedContracts.{Blanket, ObservationPacket}

  @blanket Blanket.meadow_default()
  @opts [width: 4, height: 4, preferred_token: :t1]

  @bearing [
    0.11653082557774705,
    0.11509263989559058,
    0.11509263989559058,
    0.09809922378719765,
    0.08906136853288601,
    0.11653082557774705,
    0.11653082557774705,
    0.11653082557774705,
    0.11653082557774705
  ]
  @simple [
    0.11911841580585865,
    0.1190301220759101,
    0.07911293875377966,
    0.08880312579559504,
    0.11746173434542187,
    0.11911841580585865,
    0.11911841580585865,
    0.11911841580585865,
    0.11911841580585865
  ]
  # Resonant starts in its explore context, so it equals Complex on the first tick.
  @complex [
    0.10737459291349688,
    0.11578175885812902,
    0.11578175885812861,
    0.11578175885812882,
    0.11578175885812923,
    0.10737459291349688,
    0.10737459291349688,
    0.10737459291349688,
    0.10737459291349688
  ]

  defp posterior(bundle) do
    obs =
      ObservationPacket.new(%{
        t: 0,
        channels: %{
          wall_sig: :open,
          hearing_amp: :medium,
          hearing_token: :t1,
          hearing_bearing: :east,
          self_sang_token: :none
        },
        world_run_id: "pin",
        terminal?: false,
        blanket: @blanket
      })

    agent = ActiveInferenceAgent.fresh("pin", bundle, @blanket)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
    a2.state.policy_posterior
  end

  defp assert_pinned(bundle, pinned) do
    actual = posterior(bundle)
    assert length(actual) == length(pinned)

    for {a, p} <- Enum.zip(actual, pinned), do: assert_in_delta(a, p, 1.0e-12)
  end

  test "the direction-only ConvergentBird" do
    assert_pinned(Meadow.convergent_bearing(@opts), @bearing)
  end

  test "SimpleBird" do
    assert_pinned(Meadow.simple(@opts), @simple)
  end

  @tag timeout: 300_000
  test "ComplexBird" do
    assert_pinned(Meadow.complex(@opts ++ [policy_depth: 1]), @complex)
  end

  @tag timeout: 300_000
  test "ResonantBird" do
    assert_pinned(Meadow.resonant(@opts ++ [policy_depth: 1]), @complex)
  end
end
