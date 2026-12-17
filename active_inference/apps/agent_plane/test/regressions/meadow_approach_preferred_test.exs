defmodule AgentPlane.Regressions.MeadowApproachPreferredTest do
  @moduledoc """
  The ConvergentBird could not prefer approach: its hidden state held a direction
  and no distance, so after hearing its song from the east `:move_east` got 0.098
  against 0.117 for `:stay`.

  The falsifier fixed for the model change (`docs/decisions/bird-meadow-approach.md`):
  after one observation of the preferred song, soft or medium, moving toward it
  must beat every other single action by 0.02, and beat the same move under a flat
  C by 0.02. Loud means adjacent, where the move is blocked, so it is excluded.

  Holding still is `:stay` plus singing, and the two together stay more likely
  than the move: the claim is about single actions.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow}
  alias AgentPlane.Actions.{Perceive, Plan}
  alias SharedContracts.{Blanket, ObservationPacket}

  @blanket Blanket.meadow_default()
  @margin 0.02

  defp posterior(bundle, token, amp, bearing) do
    obs =
      ObservationPacket.new(%{
        t: 0,
        channels: %{
          wall_sig: :open,
          hearing_amp: amp,
          hearing_token: token,
          hearing_bearing: bearing,
          self_sang_token: :none
        },
        world_run_id: "approach",
        terminal?: false,
        blanket: @blanket
      })

    agent = ActiveInferenceAgent.fresh("bird", bundle, @blanket)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)

    a2.state.bundle.policies
    |> Enum.zip(a2.state.policy_posterior)
    |> Enum.reduce(%{}, fn {[first | _], p}, acc -> Map.update(acc, first, p, &(&1 + p)) end)
  end

  for token <- [:t1, :t2, :t3, :t4] do
    @tag timeout: 300_000
    test "a #{token} bird prefers moving toward its song, more than it would with no preference" do
      token = unquote(token)
      opts = [width: 8, height: 8, preferred_token: token]
      bird = Meadow.convergent(opts)
      indifferent = Meadow.convergent(opts ++ [preference_strength: 0.0])

      for amp <- [:soft, :medium], bearing <- [:north, :east, :south, :west] do
        toward = :"move_#{bearing}"
        probs = posterior(bird, token, amp, bearing)
        flat = posterior(indifferent, token, amp, bearing)

        for {action, p} <- probs, action != toward do
          assert probs[toward] - p >= @margin,
                 "#{amp} #{bearing}: #{toward}=#{probs[toward]} #{action}=#{p}"
        end

        assert probs[toward] - flat[toward] >= @margin,
               "#{amp} #{bearing}: with C #{probs[toward]}, flat C #{flat[toward]}"
      end
    end
  end
end
