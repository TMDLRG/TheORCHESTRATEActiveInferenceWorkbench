defmodule AgentPlane.Regressions.Issue6ActPurityTest do
  @moduledoc """
  #6 (last point): `Act` stamped each emitted signal with a random id and the wall clock, so two
  identical `cmd/2` calls produced different directives. The id and the (logical) time are now
  pure functions of the inputs.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.Act

  @moduletag issue: [6]

  defp state do
    %{
      last_action: :stay,
      t: 3,
      # Issue #107: Act emits only a plan made for the current observation.
      last_planned_t: 3,
      agent_id: "a",
      blanket: SharedContracts.Blanket.meadow_default(),
      policy_posterior: [1.0],
      last_f: [0.0],
      last_g: [0.0],
      marginal_state_belief: [1.0],
      last_policy_best_idx: 0,
      telemetry: [],
      spec_id: nil,
      bundle_id: "b",
      family_id: nil,
      verification_status: :verified_against_source
    }
  end

  test "identical inputs give identical emitted signals" do
    {:ok, s1, %{signal: sig1}} = Act.run(%{dispatch: nil}, %{state: state()})
    {:ok, s2, %{signal: sig2}} = Act.run(%{dispatch: nil}, %{state: state()})
    assert sig1 == sig2
    assert sig1.id == sig2.id and sig1.time == sig2.time
    assert s1 == s2
  end

  test "different ticks give different ids" do
    {:ok, _, %{signal: a}} = Act.run(%{dispatch: nil}, %{state: state()})

    {:ok, _, %{signal: b}} =
      Act.run(%{dispatch: nil}, %{state: %{state() | t: 4, last_planned_t: 4}})

    refute a.id == b.id
  end
end
