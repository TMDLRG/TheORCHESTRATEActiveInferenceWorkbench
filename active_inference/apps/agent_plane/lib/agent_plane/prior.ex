defmodule AgentPlane.Prior do
  @moduledoc """
  The tau = 0 prior over the *current* hidden state, shared by `Perceive`,
  `Plan` and `SophisticatedPlan`.

  Textbook predictive prior (the receding-horizon chain's tau = 0 slot is the
  state *now*, one transition after the previous tick's belief):

      p(s_t) = B[a_{t-1}] · q(s_{t-1})

    * first tick (no previous belief)  → the bundle's `D`
    * previous belief, no action yet   → the previous belief
    * previous belief and action       → `B[a_{t-1}] · q_{t-1}` using the
      precision-weighted B (the same model both actions infer under, #10)

  Why it exists (PR-3 lab-team review of #4): once the sweep honours `ln D`,
  feeding in the previous belief *un*-propagated, or the original point-mass `D`
  (what `Perceive` used), pins the belief to the start state while the agent
  moves (`corridor_turns`: p = 1.0 on state 6 for 10 ticks).
  """

  alias ActiveInferenceCore.{DiscreteTime, Math}

  @doc "Predictive tau = 0 prior for the agent `state` (see module docs)."
  @spec predictive(map()) :: [float()]
  def predictive(%{bundle: bundle} = state) do
    case Map.get(state, :marginal_state_belief, []) do
      [] ->
        bundle.d

      [_ | _] = prev ->
        case Map.get(state, :last_action) do
          nil -> prev
          action -> propagate(bundle, prev, action)
        end
    end
  end

  @doc """
  The tau = 0 prior a planner must use this tick.

  When `Perceive` already ran for the current `t` it recorded the prior it used
  (`:prior_state_belief`, stamped `:prior_for_t`); reusing it keeps Perceive and
  Plan on the same prior even though Perceive has since advanced
  `:marginal_state_belief` to the new posterior (issue #150). Otherwise (a planner
  called directly) it is `predictive/1`.
  """
  @spec for_planning(map()) :: [float()]
  def for_planning(state) do
    case state do
      %{prior_state_belief: [_ | _] = prior, prior_for_t: t, t: t} -> prior
      _ -> predictive(state)
    end
  end

  @doc """
  True iff `beliefs` is a usable per-policy chain map for `n_policies` policies at
  `horizon`: exactly the keys `0..n_policies-1`, each a list of `horizon + 1` state
  vectors. Anything else (a shallow map from a shorter plan, 30 stale keys left by a
  deeper one, chains of another horizon) must not be reused (issues #238 / #239).
  """
  @spec beliefs_cover?(map(), non_neg_integer(), non_neg_integer()) :: boolean()
  def beliefs_cover?(beliefs, n_policies, horizon) when is_map(beliefs) do
    map_size(beliefs) == n_policies and
      Enum.all?(0..(n_policies - 1)//1, fn k ->
        case Map.get(beliefs, k) do
          chain when is_list(chain) -> length(chain) == horizon + 1
          _ -> false
        end
      end)
  end

  def beliefs_cover?(_, _, _), do: false

  defp propagate(bundle, prev, action) do
    b = DiscreteTime.apply_precision(bundle).b

    case Map.get(b, action) do
      nil -> prev
      mat -> mat |> Math.matvec(prev) |> Math.normalise()
    end
  end
end
