defmodule AgentPlane.Actions.Perceive do
  @moduledoc """
  JIDO action: sweep state beliefs using eq. 4.13 / B.5.

  Takes the newly-arrived observation packet, appends its obs-vector to the
  agent's history, and sweeps `ActiveInferenceCore.DiscreteTime.sweep_state_beliefs/7`.
  """

  use Jido.Action,
    name: "perceive",
    description: "Update state beliefs via variational message passing (eq. 4.13 / B.5).",
    schema: [
      observation: [type: :any, required: true],
      n_iters: [type: :integer, default: 8]
    ]

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.ObsAdapter
  alias AgentPlane.Telemetry.Context

  @impl true
  def run(%{observation: obs_packet, n_iters: n_iters}, context) do
    state = context.state
    # Bird Meadow extension: the bundle may declare an alternate observation
    # adapter (e.g., `AgentPlane.MeadowObsAdapter`) that knows how to project
    # multi-channel hearing observations onto the agent's flat obs vector.
    # Falling back to the maze adapter preserves backward compatibility for
    # every existing (maze-bundle) caller.
    adapter = Map.get(state.bundle, :obs_adapter, ObsAdapter)
    obs_vec = adapter.to_obs_vector(obs_packet)
    # Issue #15: fail loudly instead of letting matvec/dot truncate a vector
    # whose width does not match the bundle's A.
    :ok = AgentPlane.BundleValidator.validate_obs_vector!(state.bundle, obs_vec)

    new_history = state.obs_history ++ [obs_vec]
    new_t = length(new_history) - 1

    # Plan §8.4 — stash the provenance tuple so DiscreteTime spans can be
    # turned into equation.evaluated events with full provenance.
    # When the bundle is learning A, perception must use the Dirichlet
    # expected log E[ln A] (not ln of the mean) so this sweep stays on the
    # same generative model the planner's choose_action uses. `nil` for a
    # fixed likelihood ⇒ sweep logs `bundle.a` as before.
    #
    # Issue #10: Perceive must infer under the SAME model Plan does, so fold
    # the sensory/transition precision (gamma_a/gamma_b) into A and B here too
    # and iterate to the shared tolerance (n_iters is only a cap).
    model = DiscreteTime.apply_precision(state.bundle)
    ln_a = DiscreteTime.inference_log_a(model)

    updated_beliefs =
      Context.with_agent_context(state, fn ->
        DiscreteTime.sweep_state_beliefs(
          ensure_beliefs_initialised(state),
          model.policies,
          model.b,
          model.a,
          new_history,
          # Same predictive prior Plan uses (not the original point-mass D).
          AgentPlane.Prior.predictive(state),
          n_iters,
          ln_a: ln_a,
          tol: DiscreteTime.inference_tol()
        )
      end)

    {:ok,
     %{
       beliefs: updated_beliefs,
       obs_history: new_history,
       t: new_t
     }}
  end

  defp ensure_beliefs_initialised(%{beliefs: b}) when map_size(b) > 0, do: b
  defp ensure_beliefs_initialised(%{bundle: bundle}), do: DiscreteTime.fresh_beliefs(bundle)
end
