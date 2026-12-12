defmodule AgentPlane.Actions.Plan do
  @moduledoc """
  JIDO action: compute F, G, and the policy posterior.

  Implements eq. 4.11, 4.10, and 4.14 (with habit term E per B.9) via
  `ActiveInferenceCore.DiscreteTime.choose_action/4`. The action doesn't
  *emit* anything yet; it just records the result in agent state so the
  subsequent `Act` action can reuse it.
  """

  use Jido.Action,
    name: "plan",
    description: "Compute per-policy VFE, EFE, and policy posterior (eq. 4.14 / B.9).",
    schema: []

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.Telemetry.Context

  @impl true
  def run(params, context) do
    # Issue #282: the whole action is one telemetry scope, so every DiscreteTime
    # span it emits (precision, log A, marginals, ...) is aggregated and persisted
    # -- spans outside a scope have no provenance and used to be dropped.
    AgentPlane.Telemetry.Context.with_agent_context(context.state, fn ->
      do_run(params, context)
    end)
  end

  defp do_run(_params, context) do
    state = context.state

    # Temporal integration — use the previous step's marginal as the
    # prior D so the agent's localization accumulates evidence across
    # steps. Without this, each step would re-start from the original
    # D (point mass at start) and the belief would never sharpen
    # beyond a single-step likelihood update. On step 0
    # marginal_state_belief is still the bundle's D.
    #
    # The prior is the *predictive* one, B[a_{t-1}] q_{t-1} (AgentPlane.Prior),
    # not the raw previous belief: see the PR-3 review of #4.
    prior_d = AgentPlane.Prior.for_planning(state)

    bundle_with_prior = %{state.bundle | d: prior_d}

    result =
      Context.with_agent_context(state, fn ->
        DiscreteTime.choose_action(
          bundle_with_prior,
          state.beliefs,
          state.obs_history,
          state.t
        )
      end)

    {:ok,
     %{
       beliefs: result.beliefs,
       policy_posterior: result.policy_posterior,
       last_f: result.f,
       last_g: result.g,
       last_policy_best_idx: result.telemetry.best_policy_index,
       marginal_state_belief: result.marginal_state_belief,
       best_policy_chain: result.best_policy_chain,
       last_action: result.action
     }}
  end
end
