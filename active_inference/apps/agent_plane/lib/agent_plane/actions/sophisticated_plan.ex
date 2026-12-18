defmodule AgentPlane.Actions.SophisticatedPlan do
  @moduledoc """
  Lego-uplift Phase G — deep-horizon sophisticated inference (Ch 7).

  Extends the naïve `Plan` action with two additions:

  1. **Deeper policy horizon.** The bundle's prebuilt policies list is
     re-enumerated at a configurable depth at runtime so one canvas can
     host mazes of varying difficulty.
  2. **Beam-width pruning.** Instead of enumerating all `|A|^horizon`
     policies, at each depth we keep only the top-`beam_width` prefixes
     by discounted expected free energy (less the log habit prior), which
     avoids the combinatorial blow-up. A prefix is scored by the steps it has plus
     the best it can still achieve in the steps left
     (`ActiveInferenceCore.DiscreteTime.cost_to_go/5`). Scoring only the steps it has
     dropped the route to any goal more than a few steps off, at every width. A beam is
     still a heuristic: preferences that change over time are read at their last value for
     the steps left, and the steps left are valued as if the state were known and without the
     habit prior, so a narrow one can drop the policy the exhaustive planner would pick.
     Pruning scores match the exhaustive planner on the default exact inference
     path only: under `:mean_field_vmp` it scores predictive rollouts, not swept
     beliefs, so it can prune differently (the kept policies are still swept).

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

    # Issue #91: the same workload guards the maze builder uses (depth,
    # policies * (horizon + 1) * n_states, and the step-work budget), applied to the
    # REQUESTED horizon before any enumeration. A beam search is bounded by its width
    # and horizon instead (`BundleBuilder.beam_work/4`), on the same budget.
    case check_work(state.bundle, params) do
      :ok -> do_run(params, state, horizon)
      {:error, _} = err -> err
    end
  end

  @doc """
  The workload guards a call with `params` (`:horizon`, `:tree_policy`, `:beam_width`)
  on `bundle` must pass before anything is enumerated (issue #91): `:ok`, or
  `{:error, %Jido.Error.ValidationError{}}` with the sentence that says what to lower.
  An exhaustive search is bounded like a maze model of that depth and horizon
  (`BundleBuilder.check_step_work!/4`); a beam by `BundleBuilder.check_beam_work!/5`,
  its Perceive over the bundle's own policies included.
  """
  @spec check_work(map(), map()) :: :ok | {:error, Jido.Error.t()}
  def check_work(bundle, params) do
    n_states = length(bundle.d)
    actions = bundle.actions

    try do
      if params.tree_policy == "beam" do
        # A beam keeps at most `beam_width` policies; model them as that many
        # single-action "policies" (the budget is policies x (horizon+1) x states).
        :ok =
          AgentPlane.BundleBuilder.check_model_budget!(
            [:beam],
            1,
            params.horizon,
            n_states * max(params.beam_width, 1)
          )

        # Time as well as memory (#91): the beam's own work grows with
        # beam_width x horizon. The step's Perceive over the bundle's own policies
        # runs before it; it is counted too, at the bundle's `step_work/4` (an upper
        # bound), so no beam setting makes a decision heavier than the heaviest
        # model that ships.
        AgentPlane.BundleBuilder.check_beam_work!(
          actions,
          params.beam_width,
          params.horizon,
          n_states,
          perceive_work(bundle, n_states)
        )
      else
        :ok =
          AgentPlane.BundleBuilder.check_model_budget!(
            actions,
            params.horizon,
            params.horizon,
            n_states
          )

        # Time as well as memory (#91): an exhaustive search plans over
        # |actions|^horizon policies at that horizon, the work of a maze model of
        # that depth and horizon. The step's Perceive over the bundle's own policies
        # runs before it and is counted too, as for the beam.
        AgentPlane.BundleBuilder.check_step_work!(
          actions,
          params.horizon,
          params.horizon,
          n_states,
          perceive_work(bundle, n_states)
        )
      end
    rescue
      e in ArgumentError ->
        {:error, Jido.Error.validation_error(Exception.message(e), kind: :config)}
    end
  end

  # The step-work estimate of the bundle's own model: Perceive sweeps its policies.
  defp perceive_work(bundle, n_states) do
    depth = bundle.policies |> Enum.map(&length/1) |> Enum.max(fn -> 1 end) |> max(1)

    horizon =
      case Map.get(bundle, :horizon) do
        h when is_integer(h) and h >= 1 -> h
        _ -> 1
      end

    AgentPlane.BundleBuilder.step_work(length(bundle.actions), depth, horizon, max(n_states, 1))
  end

  defp do_run(params, state, horizon) do
    # Temporal integration — the predictive prior B[a]q (AgentPlane.Prior).
    prior_d = AgentPlane.Prior.for_planning(state)

    # Issue #152: beam pruning scores prefixes under the SAME model choose_action
    # scores under: the predictive prior and the precision-weighted A/B.
    policies = plan_policies(scoring_model(state, params), params)

    # Issue #9: the override must carry the REQUESTED depth. Leaving
    # `bundle.horizon` unchanged built belief chains at the old horizon, so a
    # deeper request silently evaluated only the old depth.
    # Issue #316: E is defined over the bundle's policies; carry it by identity.
    e = habit_for(state.bundle, policies)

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

    # Issue #146: score Perceive's chains as they are only when they were reused
    # unchanged (same policies) and Perceive's stamp matches this model; a
    # re-enumerated or re-rolled map is always swept.
    warm =
      if start_beliefs === Map.get(state, :beliefs),
        do: AgentPlane.Actions.Plan.warm_mode(state, bundle_override, prior_d),
        else: :resweep

    result =
      Context.with_agent_context(state, fn ->
        DiscreteTime.choose_action(
          bundle_override,
          start_beliefs,
          state.obs_history,
          state.t,
          warm: warm
        )
      end)

    {:ok,
     %{
       beliefs: result.beliefs,
       policy_posterior: result.policy_posterior,
       last_f: result.f,
       last_f_exact: result.f_exact,
       last_g: result.g,
       last_policy_best_idx: result.telemetry.best_policy_index,
       last_policies: policies,
       marginal_state_belief: result.marginal_state_belief,
       best_policy_chain: result.best_policy_chain,
       last_action: result.action,
       # Issue #107: the observation this plan is for; `Act` emits nothing else.
       last_planned_t: state.t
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

  # The model beam pruning scores prefixes under, built from what `choose_action`
  # scores under so the two cannot drift (issues #152 / #316): precision-weighted
  # A/B, the posterior over the current state (the predictive prior updated with
  # the latest observation), the same ambiguity vector and switch, and E.
  defp scoring_model(state, params) do
    model =
      state.bundle
      |> Map.put(:d, AgentPlane.Prior.for_planning(state))
      |> DiscreteTime.apply_precision()

    ln_a = DiscreteTime.inference_log_a(model)

    ambiguity_h =
      case Map.get(model, :dirichlet_a_counts) do
        counts when ln_a != nil and counts != nil -> Math.dirichlet_expected_entropy(counts)
        _ -> Math.ambiguity_vector(model.a)
      end

    to_go =
      DiscreteTime.cost_to_go(
        model.a,
        model.b,
        model.c,
        params.horizon + Map.get(model, :lookahead, 0),
        ambiguity: Map.get(model, :efe_ambiguity, true),
        discount: params.discount
      )

    Map.merge(model, %{
      current: current_state(model, state, ln_a),
      ambiguity_h: ambiguity_h,
      planner_discount: params.discount,
      # Indexed by the number of steps still to come after a prefix.
      to_go: List.to_tuple(to_go)
    })
  end

  # The tau = 0 posterior: a chain of length one has no transitions, only the
  # prior and the latest observation.
  defp current_state(model, state, ln_a) do
    [action | _] = model.actions

    %{0 => [posterior]} =
      DiscreteTime.sweep_state_beliefs(
        %{0 => [model.d]},
        [[action]],
        model.b,
        model.a,
        Map.get(state, :obs_history, []),
        model.d,
        1,
        ln_a: ln_a,
        precision_vector: Map.get(model, :precision_vector),
        inference_path: Map.get(model, :inference_path, DiscreteTime.inference_path())
      )

    posterior
  end

  # E over a re-enumerated (reordered, pruned, deeper or shallower) policy list,
  # matched by the policy itself. A policy longer than the bundle's inherits its
  # prefix's weight; a shorter one (or a beam prefix) sums the weights of the
  # policies that start with it.
  defp habit_for(%{e: e, policies: original}, policies) when is_list(e) do
    by_policy = original |> Enum.zip(e) |> Map.new()
    depth = original |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

    Enum.map(policies, fn policy ->
      if length(policy) >= depth do
        Map.get(by_policy, Enum.take(policy, depth), 0.0)
      else
        for {full, w} <- by_policy, List.starts_with?(full, policy), reduce: 0.0 do
          acc -> acc + w
        end
      end
    end)
  end

  defp habit_for(_bundle, _policies), do: nil

  @doc """
  Score each action `prefix` under the beam's scoring model (current-state
  posterior, precision-weighted A/B, habit prior; lower is better). Exposed so tests can pin the model
  pruning uses (issues #151 / #152).
  """
  @spec score_prefixes(map(), map(), [[atom()]]) :: [float()]
  def score_prefixes(state, params, prefixes) do
    bundle = scoring_model(state, params)

    prefixes
    |> Enum.map(fn prefix -> Enum.reduce(prefix, root(bundle), &extend(bundle, &2, &1)) end)
    |> score_all(bundle)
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

  # Beam search — at each depth, score every prefix and keep the best
  # `beam_width`. The score is what decides the policy posterior: γ times the discounted
  # EFE of the rolled-out belief and of its best continuation, less ln E. Lower is better.
  defp beam_search_policies(bundle, actions, horizon, beam_width) do
    Enum.reduce(1..horizon, [root(bundle)], fn _depth, beam ->
      prune(bundle, for(node <- beam, a <- actions, do: {node, a}), beam_width)
    end)
    |> Enum.map(& &1.prefix)
  end

  defp prune(bundle, candidates, beam_width) do
    nodes =
      bundle
      |> allowed(Enum.map(candidates, fn {node, a} -> node.prefix ++ [a] end))
      |> Enum.zip(candidates)
      |> Enum.flat_map(fn {ok?, {node, a}} -> if ok?, do: [extend(bundle, node, a)], else: [] end)

    nodes
    |> score_all(bundle)
    |> Enum.zip(nodes)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.take(beam_width)
    |> Enum.map(&elem(&1, 1))
  end

  # E = 0 makes a policy impossible (`policy_posterior` excludes it). A score alone
  # cannot express that: ln E is floored at about -36.8, which a large enough
  # -γG outweighs, and a beam left with only forbidden prefixes hits the
  # posterior's all-priors-zero fallback. So forbidden prefixes are dropped, unless
  # every one is forbidden (the same fallback as the posterior's).
  defp allowed(bundle, prefixes) do
    case habit_for(bundle, prefixes) do
      nil ->
        Enum.map(prefixes, fn _ -> true end)

      habit ->
        kept = Enum.map(habit, &(&1 > 0.0))
        if Enum.any?(kept), do: kept, else: Enum.map(kept, fn _ -> true end)
    end
  end

  defp score_all(nodes, bundle) do
    gamma = Map.get(bundle, :gamma_g, 1.0)

    habit =
      case habit_for(bundle, Enum.map(nodes, & &1.prefix)) do
        nil -> Enum.map(nodes, fn _ -> 0.0 end)
        # Issue #50: the same exact ln E as `DiscreteTime.policy_posterior/4`.
        e -> DiscreteTime.log_habit(e)
      end

    Enum.zip_with(nodes, habit, fn node, ln_e -> gamma * efe(bundle, node) - ln_e end)
  end

  # A prefix with the belief it ends in, its discounted EFE so far and the weight of its
  # next step. Extending one costs one step, however long it is.
  defp root(bundle), do: %{prefix: [], belief: bundle.current, so_far: 0.0, weight: 1.0}

  # One step through the same functions the exhaustive planner uses.
  defp extend(bundle, node, action) do
    chain = DiscreteTime.rollout_forward(node.belief, [action], bundle.b, 1)

    %{total: g} =
      DiscreteTime.expected_free_energy(chain, bundle.a, c_at(bundle.c, node), 0,
        ambiguity: Map.get(bundle, :efe_ambiguity, true),
        ambiguity_h: bundle.ambiguity_h
      )

    %{
      prefix: node.prefix ++ [action],
      belief: List.last(chain),
      so_far: node.so_far + node.weight * g,
      weight: node.weight * bundle.planner_discount
    }
  end

  # The preferences that apply to the step after `node` (one C, or one per time step).
  defp c_at([first | _] = per_tau, node) when is_list(first),
    do: Enum.at(per_tau, min(length(node.prefix) + 1, length(per_tau) - 1))

  defp c_at(c, _node), do: c

  # Discounted EFE of a prefix plus that of its best continuation.
  defp efe(bundle, node) do
    left = max(tuple_size(bundle.to_go) - 1 - length(node.prefix), 0)
    node.so_far + node.weight * Math.dot(node.belief, elem(bundle.to_go, left))
  end
end
