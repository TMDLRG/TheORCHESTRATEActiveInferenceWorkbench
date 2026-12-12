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

  defp propagate(bundle, prev, action) do
    b = DiscreteTime.apply_precision(bundle).b

    case Map.get(b, action) do
      nil -> prev
      mat -> mat |> Math.matvec(prev) |> Math.normalise()
    end
  end
end
