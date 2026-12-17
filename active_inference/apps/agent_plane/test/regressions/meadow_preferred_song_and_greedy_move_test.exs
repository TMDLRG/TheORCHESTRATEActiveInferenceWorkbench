defmodule AgentPlane.Regressions.MeadowPreferredSongAndGreedyMoveTest do
  @moduledoc """
  Two Bird Meadow defects found while re-checking the December 2026 audit closures.

    1. ConvergentBird's likelihood gave all four song tokens the same probability
       under every state, so the preferred token could not change anything: birds
       preferring different songs had identical action probabilities.
    2. `GreedyLoudest` published the NEXT state as the current belief, and the next
       tick's predictive prior applied the same move a second time.

  The first set now runs against the offset ConvergentBird, whose hidden state
  has a distance as well as a direction.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow, Prior}
  alias AgentPlane.Actions.{GreedyLoudest, Perceive, Plan}
  alias SharedContracts.{Blanket, ObservationPacket}

  @blanket Blanket.meadow_default()
  @tokens [:t1, :t2, :t3, :t4]

  defp bird(preferred) do
    bundle =
      Meadow.convergent_offset(width: 8, height: 8, preferred_token: preferred, rng_seed: 1)

    ActiveInferenceAgent.fresh("bird", bundle, @blanket)
  end

  defp heard(token, bearing) do
    ObservationPacket.new(%{
      t: 0,
      channels: %{
        wall_sig: :open,
        hearing_amp: :medium,
        hearing_token: token,
        hearing_bearing: bearing,
        self_sang_token: :none
      },
      world_run_id: "meadow-regression",
      terminal?: false,
      blanket: @blanket
    })
  end

  # {P(partner lies in `bearing`), P(move that way)} after one observation.
  defp after_hearing(preferred, token, bearing) do
    {perceived, _} =
      ActiveInferenceAgent.cmd(bird(preferred), {Perceive, %{observation: heard(token, bearing)}})

    {planned, _} = ActiveInferenceAgent.cmd(perceived, Plan)

    in_bearing =
      perceived.state.bundle.dims.offsets
      |> Enum.zip(perceived.state.marginal_state_belief)
      |> Enum.filter(fn {offset, _p} -> Meadow.bearing_of(offset, {0, 0}) == bearing end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.sum()

    index = Enum.find_index(planned.state.bundle.actions, &(&1 == :"move_#{bearing}"))
    {in_bearing, Enum.at(planned.state.policy_posterior, index)}
  end

  describe "ConvergentBird's preferred song" do
    test "hearing it places the partner in that direction; another song does not" do
      for preferred <- @tokens do
        other = Enum.find(@tokens, &(&1 != preferred))
        {matching, _} = after_hearing(preferred, preferred, :east)
        {mismatched, _} = after_hearing(preferred, other, :east)

        assert matching > 0.8
        # A different song says nothing about where the matching partner is.
        assert mismatched < 0.3
      end
    end

    test "birds preferring different songs act differently on the same sound" do
      {_, likes_it} = after_hearing(:t1, :t1, :east)
      {_, likes_another} = after_hearing(:t3, :t1, :east)

      assert likes_it - likes_another > 0.02
    end
  end

  describe "GreedyLoudest belief bookkeeping" do
    # Three states in a row; :step moves one to the right. Observation i reads state i.
    # log C prefers observation 2, so greedy steps right from state 0.
    defp row_world do
      %{
        a: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
        b: %{
          stay: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
          step: [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 1.0]]
        },
        c: [-9.0, -1.0, 0.0],
        d: [1.0, 0.0, 0.0],
        actions: [:stay, :step]
      }
    end

    test "the chosen move is applied once by the next tick, not twice" do
      state = %{bundle: row_world(), marginal_state_belief: [1.0, 0.0, 0.0]}

      assert {:ok, out} = GreedyLoudest.run(%{}, %{state: state})
      assert out.last_action == :step

      next = Prior.predictive(Map.merge(state, out))
      assert_in_delta Enum.at(next, 1), 1.0, 1.0e-9
      assert_in_delta Enum.at(next, 2), 0.0, 1.0e-9
    end
  end
end
