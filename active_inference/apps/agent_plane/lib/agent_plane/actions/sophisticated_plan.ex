defmodule AgentPlane.Actions.SophisticatedPlan do
  @moduledoc """
  Lego-uplift Phase G — deep-horizon sophisticated inference (Ch 7).

  Extends the naïve `Plan` action with two additions:

  1. **Deeper policy horizon.** The bundle's prebuilt policies list is
     re-enumerated at a configurable depth at runtime so one canvas can
     host mazes of varying difficulty.
  2. **Beam-width pruning.** Instead of enumerating all `|A|^horizon`
     policies, at each depth we keep only the top-`beam_width` prefixes
     by single-step ambiguity. Solves the deceptive dead-end maze the
     naïve planner wall-bumps on, without combinatorial blow-up.

  Mode `:exhaustive` keeps the full enumeration; `:beam` applies the
  prune. Every call emits an `equation.evaluated` span through the same
  `with_agent_context` wrapper as the naïve planner so Glass can show
  the rollout tree.
  """

  use Jido.Action,
    name: "sophisticated_plan",
    description:
      "Deep-horizon iterative policy search with optional beam-width pruning (eq 4.14 / Ch 7).",
    schema: [
      horizon: [type: :integer, default: 5],
      tree_policy: [type: :string, default: "exhaustive"],
      beam_width: [type: :integer, default: 8],
      discount: [type: :float, default: 0.95]
    ]

  alias ActiveInferenceCore.{DiscreteTime, Math}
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

  defp do_run(params, context) do
    state = context.state

    # Horizon must be at least one step (a zero/negative request would build an
    # empty policy set).
    horizon = max(params.horizon, 1)
    # Issue #154: a beam keeps at least one prefix (0 kept none; a negative width made
    # `Enum.take` keep the WORST prefixes), whatever a direct caller sends.
    params = %{params | horizon: horizon, beam_width: max(params.beam_width, 1)}

    # Issue #91: the same workload guard the builders use (depth and
    # policies * (horizon + 1) * n_states), applied to the REQUESTED horizon
    # before any enumeration. A beam search is bounded by its width instead.
    case guard(state, params) do
      :ok -> do_run(params, state, horizon)
      {:error, _} = err -> err
    end
  end

  defp guard(state, params) do
    n_states = length(state.bundle.d)
    actions = state.bundle.actions

    try do
      if params.tree_policy == "beam" do
        # A beam keeps at most `beam_width` policies; model them as that many
        # single-action "policies" (the budget is policies x (horizon+1) x states).
        AgentPlane.BundleBuilder.check_model_budget!(
          [:beam],
          1,
          params.horizon,
          n_states * max(params.beam_width, 1)
        )
      else
        AgentPlane.BundleBuilder.check_model_budget!(
          actions,
          params.horizon,
          params.horizon,
          n_states
        )
      end
    rescue
      e in ArgumentError ->
        {:error, Jido.Error.validation_error(Exception.message(e), kind: :config)}
    end
  end

  defp do_run(params, state, horizon) do
    # Temporal integration — the predictive prior B[a]q (AgentPlane.Prior).
    prior_d = AgentPlane.Prior.for_planning(state)

    # Issue #152: beam pruning scores prefixes under the SAME model choose_action
    # scores under: the predictive prior and the precision-weighted A/B.
    policies = plan_policies(scoring_model(state, params), params)

    # Issue #9: the override must carry the REQUESTED depth. Leaving
    # `bundle.horizon` unchanged built belief chains at the old horizon, so a
    # deeper request silently evaluated only the old depth. The habit prior E is
    # keyed to the old policy list; drop it when the lengths no longer match.
    e =
      case state.bundle[:e] do
        e when is_list(e) and length(e) == length(policies) -> e
        _ -> nil
      end

    bundle_override =
      Map.merge(state.bundle, %{
        policies: policies,
        d: prior_d,
        horizon: horizon,
        policy_depth: horizon,
        e: e
      })

    # `choose_action` calls `sweep_state_beliefs`, which does
    # `Map.fetch!(beliefs, pi)` for every policy index in `policies`.
    # Issue #151: when the policy list is unchanged, reuse Perceive's posterior
    # (exactly what `Plan` does). When it was re-enumerated the old map is keyed
    # by the wrong indices, so warm-start the new chains from Perceive's tau = 0
    # posterior (not the start D) rolled forward under each new policy.
    start_beliefs =
      Context.with_agent_context(state, fn ->
        warm_start(state, bundle_override, policies)
      end)

    result =
      Context.with_agent_context(state, fn ->
        DiscreteTime.choose_action(
          bundle_override,
          start_beliefs,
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
       last_policies: policies,
       marginal_state_belief: result.marginal_state_belief,
       best_policy_chain: result.best_policy_chain,
       last_action: result.action
     }}
  end

  defp warm_start(state, bundle_override, policies) do
    prev = Map.get(state, :beliefs) || %{}

    bundle_policies = state.bundle.policies

    cond do
      # Reuse only a map that covers exactly these policies at the requested horizon.
      policies == bundle_policies and
          AgentPlane.Prior.beliefs_cover?(prev, length(policies), bundle_override.horizon) ->
        prev

      # Warm-start from Perceive's tau = 0 posterior, averaging ONLY the chains Perceive
      # just swept: the bundle's own policies at the bundle horizon (#239).
      AgentPlane.Prior.beliefs_cover?(prev, length(bundle_policies), state.bundle.horizon) ->
        # Perceive's tau = 0 slot is the posterior over the current state for every
        # policy; their average is the policy-independent current belief.
        current =
          prev
          |> Map.values()
          |> Enum.map(&hd/1)
          |> Enum.reduce(&Math.add/2)
          |> Math.normalise()

        model = DiscreteTime.apply_precision(bundle_override)

        policies
        |> Enum.with_index()
        |> Map.new(fn {policy, pi} ->
          {pi, DiscreteTime.rollout_forward(current, policy, model.b, bundle_override.horizon)}
        end)

      true ->
        DiscreteTime.fresh_beliefs(DiscreteTime.apply_precision(bundle_override))
    end
  end

  # The model beam pruning scores prefixes under: predictive prior as D and the
  # precision-weighted A/B (the one `choose_action` applies), so pruning and
  # action scoring cannot drift (issue #152).
  defp scoring_model(state, params) do
    state.bundle
    |> Map.merge(%{d: AgentPlane.Prior.for_planning(state), planner_discount: params.discount})
    |> DiscreteTime.apply_precision()
  end

  @doc """
  Score each action `prefix` under the beam's scoring model (predictive prior,
  precision-weighted A/B; lower is better). Exposed so tests can pin the model
  pruning uses (issues #151 / #152).
  """
  @spec score_prefixes(map(), map(), [[atom()]]) :: [float()]
  def score_prefixes(state, params, prefixes) do
    bundle = scoring_model(state, params)
    Enum.map(prefixes, &score_prefix(bundle, &1))
  end

  defp plan_policies(bundle, %{horizon: horizon, tree_policy: tree_policy, beam_width: beam_width}) do
    actions = bundle.actions

    case tree_policy do
      "beam" -> beam_search_policies(bundle, actions, horizon, beam_width)
      _ -> enumerate_policies(actions, horizon)
    end
  end

  defp enumerate_policies(actions, horizon) do
    AgentPlane.BundleBuilder.enumerate_policies(actions, horizon)
  end

  # Beam search — at each depth, score every prefix by the discounted cumulative
  # per-step cost of its rolled-out belief and keep the best `beam_width`.
  # The per-step cost is the EFE of that step: ambiguity (expected entropy of
  # the likelihood) + risk KL[predicted outcomes || C]. Using ambiguity alone
  # (as before) could discard exactly the goal-directed prefixes. Lower is better.
  defp beam_search_policies(bundle, actions, horizon, beam_width) do
    initial = Enum.map(actions, &[&1])
    initial_beam = prune(bundle, initial, beam_width)

    # `//1`: horizon <= 1 is an empty range (the default 2..1 would run twice).
    Enum.reduce(2..horizon//1, initial_beam, fn _depth, beam ->
      expanded = for prefix <- beam, a <- actions, do: prefix ++ [a]
      prune(bundle, expanded, beam_width)
    end)
  end

  defp prune(bundle, prefixes, beam_width) do
    prefixes
    |> Enum.map(&{score_prefix(bundle, &1), &1})
    |> Enum.sort_by(fn {s, _} -> s end)
    |> Enum.take(beam_width)
    |> Enum.map(fn {_, p} -> p end)
  end

  defp score_prefix(%{b: b_per_action, a: a, d: d, c: c} = bundle, prefix) do
    h = Math.ambiguity_vector(a)
    discount = Map.get(bundle, :planner_discount, 0.95)
    p_c = c |> first_c() |> Enum.map(&:math.exp/1)

    prefix
    |> Enum.reduce({d, 0.0, 1.0}, fn act, {s_curr, acc, w} ->
      b = Map.fetch!(b_per_action, act)
      s_next = Math.matvec(b, s_curr)
      q_o = Math.matvec(a, s_next)
      step = Math.dot(h, s_next) + Math.kl(q_o, p_c)
      {s_next, acc + w * step, w * discount}
    end)
    |> elem(1)
  end

  # `c` is a log-preference vector, or a list of them (one per tau): use tau 0.
  defp first_c([[_ | _] = first | _]), do: first
  defp first_c(c), do: c
end
