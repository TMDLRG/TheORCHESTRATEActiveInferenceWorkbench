defmodule AgentPlane.EquationMap do
  @moduledoc """
  Plan §8.4 — authoritative mapping from `{module, fn_name, arity}` in the
  Active Inference math core to equation IDs in
  `ActiveInferenceCore.Equations`.

  Glass Engine uses this to turn raw
  `[:active_inference_core, :discrete_time, :call]` telemetry spans into
  `equation.evaluated` events with a concrete `equation_id` that resolves
  in the registry.

  Invariants (verified by `AgentPlane.EquationMapTest`):
  - every mapped id is a real `%Equation{}` in the registry,
  - every public `DiscreteTime` function has a mapping.
  """

  alias ActiveInferenceCore.DiscreteTime

  @table %{
    {DiscreteTime, :predict_obs, 2} => "eq_4_10_efe_linear_algebra",
    # Every exported arity (issue #96): defaults generate the shorter arities and
    # telemetry is keyed by exact {module, fn, arity}.
    {DiscreteTime, :update_state_beliefs, 7} => "eq_4_13_state_belief_update",
    {DiscreteTime, :update_state_beliefs, 8} => "eq_4_13_state_belief_update",
    {DiscreteTime, :sweep_state_beliefs, 6} => "eq_4_13_state_belief_update",
    {DiscreteTime, :sweep_state_beliefs, 7} => "eq_4_13_state_belief_update",
    {DiscreteTime, :sweep_state_beliefs, 8} => "eq_4_13_state_belief_update",
    # Issue #146: the same sweep, also saying how it ended.
    {DiscreteTime, :sweep_state_beliefs_with_stats, 6} => "eq_4_13_state_belief_update",
    {DiscreteTime, :sweep_state_beliefs_with_stats, 7} => "eq_4_13_state_belief_update",
    {DiscreteTime, :sweep_state_beliefs_with_stats, 8} => "eq_4_13_state_belief_update",
    {DiscreteTime, :variational_free_energy, 6} => "eq_4_11_vfe_linear_algebra",
    {DiscreteTime, :variational_free_energy, 7} => "eq_4_11_vfe_linear_algebra",
    # Issue #50: the same functional with exact logs (report-only).
    {DiscreteTime, :variational_free_energy_exact, 6} => "eq_4_11_vfe_linear_algebra",
    {DiscreteTime, :variational_free_energy_exact, 7} => "eq_4_11_vfe_linear_algebra",
    {DiscreteTime, :expected_free_energy, 3} => "eq_4_10_efe_linear_algebra",
    {DiscreteTime, :expected_free_energy, 4} => "eq_4_10_efe_linear_algebra",
    {DiscreteTime, :expected_free_energy, 5} => "eq_4_10_efe_linear_algebra",
    # The same per-state G, summed over the best continuation of a plan.
    {DiscreteTime, :cost_to_go, 4} => "eq_4_10_efe_linear_algebra",
    {DiscreteTime, :cost_to_go, 5} => "eq_4_10_efe_linear_algebra",
    {DiscreteTime, :policy_posterior, 2} => "eq_4_14_policy_posterior",
    {DiscreteTime, :policy_posterior, 3} => "eq_4_14_policy_posterior",
    {DiscreteTime, :policy_posterior, 4} => "eq_4_14_policy_posterior",
    {DiscreteTime, :choose_action, 4} => "eq_4_14_policy_posterior",
    {DiscreteTime, :choose_action, 5} => "eq_4_14_policy_posterior",
    # Issue #50: ln E, the habit term of the policy posterior.
    {DiscreteTime, :log_habit, 1} => "eq_4_14_policy_posterior",
    {DiscreteTime, :marginal_over_policies, 3} => "eq_4_14_policy_posterior",
    {DiscreteTime, :fresh_beliefs, 1} => "eq_4_6_pomdp_prior_over_states",
    {DiscreteTime, :rollout_forward, 4} => "eq_4_6_pomdp_prior_over_states",
    # Precision (gamma_a / gamma_b) reshapes the likelihood A before inference.
    {DiscreteTime, :apply_precision, 1} => "eq_4_5_pomdp_likelihood",
    # ln E[A] from Dirichlet counts feeds the accuracy term of the VFE.
    {DiscreteTime, :inference_log_a, 1} => "eq_4_11_vfe_linear_algebra"
  }

  @spec lookup(module(), atom(), non_neg_integer()) :: String.t() | nil
  def lookup(module, fn_name, arity), do: Map.get(@table, {module, fn_name, arity})

  @spec all() :: %{{module(), atom(), non_neg_integer()} => String.t()}
  def all, do: @table
end
