defmodule AgentPlane.Actions.Perceive do
  @moduledoc """
  JIDO action: sweep state beliefs using eq. 4.13 / B.5.

  Takes the newly-arrived observation packet, appends its obs-vector to the
  agent's history, and sweeps `ActiveInferenceCore.DiscreteTime.sweep_state_beliefs/7`.

  `n_iters` is an upper limit on eq-4.13 passes; the sweep stops once no belief
  changes by more than 1e-6 (the default exact path stops after one or two passes).
  The default is the library cap `DiscreteTime.inference_max_iters/0` (64, issue #146).
  On the optional mean-field path the result is stamped (`:inference_stamp`: passes,
  whether it converged, and a fingerprint of the model it swept) so `Plan` can score
  these very chains instead of sweeping again. A sweep that reached the limit first
  is marked "stopped at the pass limit; not converged" (`converged?: false`).
  """

  use Jido.Action,
    name: "perceive",
    description: "Update state beliefs via variational message passing (eq. 4.13 / B.5).",
    schema: [
      observation: [type: :any, required: true],
      # Must equal DiscreteTime.inference_max_iters/0 (a test checks it, issue #146).
      n_iters: [type: :integer, default: 64]
    ]

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.ObsAdapter
  alias AgentPlane.Telemetry.Context

  # Number of recent observations kept in `obs_history` (the latest is the one used).
  @history_window 64

  @impl true
  def run(params, context) do
    # Issue #282: the whole action is one telemetry scope, so every DiscreteTime
    # span it emits (precision, log A, marginals, ...) is aggregated and persisted
    # -- spans outside a scope have no provenance and used to be dropped.
    obs = Map.get(params, :observation)

    run_id =
      (is_map(obs) && Map.get(obs, :world_run_id)) || Map.get(context.state, :world_run_id)

    AgentPlane.Telemetry.Context.with_agent_context(
      Map.put(context.state, :world_run_id, run_id),
      fn -> do_run(params, context) end
    )
  end

  defp do_run(%{observation: obs_packet, n_iters: n_iters}, context) do
    state = context.state
    # Bird Meadow extension: the bundle may declare an alternate observation
    # adapter (e.g., `AgentPlane.MeadowObsAdapter`) that knows how to project
    # multi-channel hearing observations onto the agent's flat obs vector.
    # Falling back to the maze adapter preserves backward compatibility for
    # every existing (maze-bundle) caller.
    adapter = Map.get(state.bundle, :obs_adapter, ObsAdapter)
    obs_vec = to_obs_vector(adapter, obs_packet, state.bundle)
    # Issue #15: fail loudly instead of letting matvec/dot truncate a vector
    # whose width does not match the bundle's A.
    :ok = AgentPlane.BundleValidator.validate_obs_vector!(state.bundle, obs_vec)

    # Issue #28 section 9: keep a sliding window of the last @history_window
    # observations (only the latest feeds inference), so memory and the per-tick copy
    # no longer grow with episode length. `t` is exact: derived from the history length
    # while the window has not filled, from the t counter afterwards.
    full? = length(state.obs_history) >= @history_window
    new_history = Enum.take(state.obs_history ++ [obs_vec], -@history_window)
    new_t = if full?, do: state.t + 1, else: length(new_history) - 1

    # Plan §8.4 — stash the provenance tuple so DiscreteTime spans can be
    # turned into equation.evaluated events with full provenance.
    # When the bundle is learning A, perception uses the log-likelihood built from
    # the counts (`inference_log_a/1`), the same model the planner's choose_action
    # uses. `nil` for a fixed likelihood ⇒ sweep logs `bundle.a` as before.
    #
    # Issue #10: Perceive must infer under the SAME model Plan does, so fold
    # the sensory/transition precision (gamma_a/gamma_b) into A and B here too
    # and iterate to the shared tolerance (n_iters is only a cap).
    model = DiscreteTime.apply_precision(state.bundle)
    ln_a = DiscreteTime.inference_log_a(model)
    prior = AgentPlane.Prior.predictive(state)

    # Issue #84: the run id travels with the observation; record it so every
    # later span of this agent (Plan/Act too) carries `world_run_id`.
    run_id =
      (is_map(obs_packet) && Map.get(obs_packet, :world_run_id)) || Map.get(state, :world_run_id)

    path = Map.get(state.bundle, :inference_path, DiscreteTime.inference_path())

    {updated_beliefs, sweep} =
      Context.with_agent_context(Map.put(state, :world_run_id, run_id), fn ->
        DiscreteTime.sweep_state_beliefs_with_stats(
          ensure_beliefs_initialised(state),
          model.policies,
          model.b,
          model.a,
          new_history,
          # Same predictive prior Plan uses (not the original point-mass D).
          prior,
          n_iters,
          ln_a: ln_a,
          precision_vector: Map.get(state.bundle, :precision_vector),
          inference_path: path,
          tol: DiscreteTime.inference_tol()
        )
      end)

    # Issue #146: on the mean-field path, stamp the sweep so Plan can score these chains
    # as they are when nothing it would sweep with has changed. The default exact path
    # is left exactly as it was (Plan's continuation there ends after one pass).
    stamp =
      if path == :mean_field_vmp do
        %{
          t: new_t,
          passes: sweep.passes,
          converged?: sweep.converged?,
          fingerprint: DiscreteTime.inference_fingerprint(model, ln_a, prior, new_history)
        }
      end

    {:ok,
     %{
       beliefs: updated_beliefs,
       obs_history: new_history,
       t: new_t,
       world_run_id: run_id,
       # Issue #150: publish the CURRENT posterior (tau = 0 slot, averaged over
       # the policy posterior when one exists) so perception-only runs (planner
       # :none) advance instead of re-using the initial D forever, and so the
       # heatmap tracks the evidence. Plan/SophisticatedPlan overwrite it with
       # their policy-weighted marginal as before.
       marginal_state_belief: current_marginal(updated_beliefs, state),
       # The tau = 0 prior used THIS tick. Planners read it back (see
       # `AgentPlane.Prior.for_planning/1`) so they do not propagate the
       # just-advanced marginal a second time (which would count the evidence twice).
       prior_state_belief: prior,
       prior_for_t: new_t,
       inference_stamp: stamp
     }}
  end

  # An adapter whose encoding depends on the model (the two-level agent's: its width is
  # 64 x the number of regions of the maze) exports `to_obs_vector/2` and is given the
  # bundle. `function_exported?/3` is false for a module that is not loaded yet.
  defp to_obs_vector(adapter, obs_packet, bundle) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :to_obs_vector, 2),
      do: adapter.to_obs_vector(obs_packet, bundle),
      else: adapter.to_obs_vector(obs_packet)
  end

  defp current_marginal(beliefs, state) do
    pi_post = Map.get(state, :policy_posterior) || []

    weights =
      if length(pi_post) == map_size(beliefs),
        do: pi_post,
        else: List.duplicate(1.0 / map_size(beliefs), map_size(beliefs))

    DiscreteTime.marginal_over_policies(beliefs, weights, 0)
  end

  # Reuse the previous chains only when they exactly cover the bundle's policies at its
  # horizon; a map left by a different-depth plan (stale keys, other chain length) is
  # rebuilt from the prior instead of being swept partially (issues #238 / #239).
  defp ensure_beliefs_initialised(%{beliefs: b, bundle: bundle}) when map_size(b) > 0 do
    if AgentPlane.Prior.beliefs_cover?(b, length(bundle.policies), bundle.horizon),
      do: b,
      else: DiscreteTime.fresh_beliefs(bundle)
  end

  defp ensure_beliefs_initialised(%{bundle: bundle}), do: DiscreteTime.fresh_beliefs(bundle)
end
