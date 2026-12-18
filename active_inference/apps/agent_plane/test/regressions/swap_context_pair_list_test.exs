defmodule AgentPlane.Regressions.SwapContextPairListTest do
  @moduledoc """
  `SwapContext` returned the whole bundle for Jido to merge into the agent state.
  The merge takes a list of pairs for a keyword list, and ConvergentBird's bundle
  holds one (`dims.offsets`), so swapping that bird's C raised `ArgumentError` out
  of `cmd/2`. Nothing on a page reached it (only the earlier Resonant model swaps
  C). The action now writes `bundle.c` alone.
  """
  use ExUnit.Case, async: true

  # The refused swap is logged by Jido; that is expected.
  @moduletag capture_log: true

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.SwapContext
  alias AgentPlane.BundleBuilder.Meadow
  alias Jido.Agent.Directive
  alias SharedContracts.Blanket

  @blanket Blanket.meadow_default()

  test "a ConvergentBird's C can be swapped, and nothing else in the bundle changes" do
    bundle = Meadow.convergent(width: 4, height: 4, d_max: 7, preferred_token: :t1)
    assert Enum.all?(bundle.dims.offsets, &match?({_, _}, &1))

    flat =
      Meadow.convergent(
        width: 4,
        height: 4,
        d_max: 7,
        preferred_token: :t1,
        preference_strength: 0.0
      ).c

    refute flat == bundle.c

    agent = ActiveInferenceAgent.fresh("bird", bundle, @blanket)
    assert {swapped, []} = ActiveInferenceAgent.cmd(agent, {SwapContext, %{c: flat}})

    assert swapped.state.bundle.c == flat
    assert Map.delete(swapped.state.bundle, :c) == Map.delete(bundle, :c)
    assert Map.delete(swapped.state, :bundle) == Map.delete(agent.state, :bundle)
  end

  test "the earlier Resonant model still swaps between its two contexts" do
    bundle = Meadow.resonant_swap(width: 4, height: 4, preferred_token: :t1, policy_depth: 1)
    duet = bundle.resonant_meta.contexts.duet
    agent = ActiveInferenceAgent.fresh("bird", bundle, @blanket)

    assert {swapped, []} = ActiveInferenceAgent.cmd(agent, {SwapContext, %{c: duet}})
    assert swapped.state.bundle == %{bundle | c: duet}
  end

  test "a C of the wrong length is still refused and leaves the bird as it was" do
    bundle = Meadow.convergent(width: 4, height: 4, d_max: 7, preferred_token: :t1)
    agent = ActiveInferenceAgent.fresh("bird", bundle, @blanket)

    assert {same, [%Directive.Error{}]} =
             ActiveInferenceAgent.cmd(agent, {SwapContext, %{c: [0.0, 0.0]}})

    assert same.state.bundle == bundle
  end
end
