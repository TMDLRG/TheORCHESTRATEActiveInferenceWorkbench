defmodule AgentPlane.Actions.SwapContext do
  @moduledoc """
  JIDO action: replace the agent's `bundle.c` (log-preference vector) with
  a new vector.

  Written for the Resonant tier the Bird Meadow had until December 2026
  (`AgentPlane.BundleBuilder.Meadow.resonant_swap/1`), which swaps between an
  `:explore` and a `:duet` C without leaving the Jido-pure boundary: the change
  is applied by the strategy inside `cmd/2`, not by the episode writing to
  `agent.state.bundle.c`. No tier on the Meadow page uses it now.

  Only `bundle.c` is written (a `Jido.Agent.StateOp.SetPath`). Returning the
  whole bundle for Jido to merge into the state failed for any bundle that
  holds a list of pairs, which the merge takes for a keyword list:
  ConvergentBird's `dims.offsets` raised `ArgumentError` out of `cmd/2`.
  """

  use Jido.Action,
    name: "swap_context",
    description: "Atomically swap the agent's C-preference vector via the cmd/2 strategy.",
    schema: [
      c: [type: {:list, :float}, required: true]
    ]

  @impl true
  def run(%{c: new_c}, context) do
    state = context.state
    new_bundle = Map.put(state.bundle, :c, new_c)

    # Issue #28 §3/§14: a wrong-length C used to be accepted and the EFE risk
    # term silently truncated. Check the swapped bundle like any other.
    case AgentPlane.BundleValidator.validate(new_bundle) do
      :ok -> {:ok, %{}, [%Jido.Agent.StateOp.SetPath{path: [:bundle, :c], value: new_c}]}
      {:error, error} -> {:error, error}
    end
  end
end
