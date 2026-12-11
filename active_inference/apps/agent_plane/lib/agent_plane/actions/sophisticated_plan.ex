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
    state = context.state

    # Horizon must be at least one step (a zero/negative request would build an
    # empty policy set).
    horizon = max(params.horizon, 1)
    params = %{params | horizon: horizon}
    # Temporal integration — the predictive prior B[a]q (AgentPlane.Prior).
    prior_d = AgentPlane.Prior.predictive(state)

    # Beam pruning scores prefixes from the *current* belief, not the original D.
    scoring_bundle = Map.merge(state.bundle, %{d: prior_d, planner_discount: params.discount})
    policies = plan_policies(scoring_bundle, params)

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
    # When we re-enumerate policies here the existing state.beliefs
    # map is keyed by the bundle's original policy indices, so we must
    # initialise a fresh per-policy belief map that matches the new
    # `policies` list.
    fresh =
      Context.with_agent_context(state, fn ->
        DiscreteTime.fresh_beliefs(bundle_override)
      end)

    result =
      Context.with_agent_context(state, fn ->
        DiscreteTime.choose_action(
          bundle_override,
          fresh,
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
