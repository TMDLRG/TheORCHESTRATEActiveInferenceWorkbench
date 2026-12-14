defmodule AgentPlane.Actions.DirichletUpdateB do
  @moduledoc """
  Lego-uplift Phase H — online Dirichlet update to B per action (eq 7.10).

  After each action `a` taken with state belief transitioning from
  q(s_t) to q(s_{t+1}):

      α_B[a][s', s] ← α_B[a][s', s] + η · q(s_{t+1} = s') · q(s_t = s)

  The rebuilt B[a] is the column-stochastic normalisation of α_B[a].

  ## Which action is credited (issue #8)

  The transition `q(s_{t-1}) → q(s_t)` was produced by the action taken at the
  PREVIOUS tick, not by `state.last_action` (which is the action just chosen for
  the NEXT transition). The action therefore rotates through the bundle exactly
  like the marginal does (`:prev_action` next to `:prev_marginal_state_belief`)
  and is the one credited. Counts are seeded from the existing
  `α_B[a] = prior_concentration · B[a]` (no floor, so zeros stay zero), and the
  action is a no-op unless `bundle.learning_enabled` is true.

  > #### Reference-implementation-sensitive {: .warning}
  >
  > B (and habit E) learning is **reference-implementation-sensitive**: the
  > exact expected-statistic placement for transition/habit learning varies
  > across reference implementations (the outer-product weighting, whether the
  > smoothed pairwise marginal q(s_{t+1}, s_t) or the product of marginals is
  > used, and whether inference consumes the Dirichlet mean or the expected log
  > E[ln B] = ψ(α) − ψ(Σα)). We therefore do **not** claim B/E learning is
  > exact against Parr, Pezzulo & Friston (2022). The A-likelihood path is the
  > one with a defined rule for what inference consumes — see
  > `ActiveInferenceCore.DiscreteTime.inference_log_a/1` (ln E[A]) and
  > `AgentPlane.Actions.DirichletUpdateA`.
  """

  use Jido.Action,
    name: "dirichlet_update_b",
    description: "Online per-action Dirichlet update to B (eq 7.10).",
    schema: [
      prior_concentration: [type: :float, default: 1.0],
      learning_rate: [type: :float, default: 1.0],
      decay: [type: :float, default: 1.0]
    ]

  alias AgentPlane.DirichletCounts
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

  defp do_run(%{prior_concentration: alpha0, learning_rate: eta} = params, context) do
    decay = Map.get(params, :decay, 1.0)

    cond do
      err = params_error(alpha0, eta, decay) ->
        err

      Map.get(context.state.bundle, :learning_enabled, false) ->
        learn(context.state, alpha0, eta, decay)

      true ->
        {:ok, %{}}
    end
  end

  # Issue #236: a non-positive concentration or negative rate produced negative or
  # infinite "probabilities" that poisoned all later inference.
  defp params_error(alpha0, eta, decay) do
    cond do
      not (is_number(decay) and decay > 0 and decay <= 1) ->
        {:error,
         Jido.Error.validation_error("decay must be in (0, 1], got #{inspect(decay)}",
           kind: :config
         )}

      not (is_number(alpha0) and alpha0 > 0) ->
        {:error,
         Jido.Error.validation_error("prior_concentration must be > 0, got #{inspect(alpha0)}",
           kind: :config
         )}

      not (is_number(eta) and eta >= 0) ->
        {:error,
         Jido.Error.validation_error("learning_rate must be >= 0, got #{inspect(eta)}",
           kind: :config
         )}

      true ->
        nil
    end
  end

  defp learn(state, alpha0, eta, decay) do
    bundle = state.bundle
    # The action that PRODUCED q_prev -> q_now (issue #8): recorded last tick.
    action = Map.get(bundle, :prev_action)
    chosen = state[:last_action]

    # Audit fix (external review C2, v1+v2): `marginal_state_belief` lives on
    # `state`, not the `bundle`. The previous `Map.get(bundle, :marginal_state_belief, nil)`
    # always returned nil, hitting the no-op branch below — DirichletUpdateB
    # was silently dead on every call. `prev_marginal_state_belief` is still
    # bundle-sourced because DirichletUpdateB writes it back to the bundle on
    # line 53 below, so the per-tick rotation continues to work for tick 1
    # onward (tick 0 correctly skips with q_prev == nil).
    q_prev = Map.get(bundle, :prev_marginal_state_belief, nil)

    q_now =
      case state.marginal_state_belief do
        [] -> nil
        [_ | _] = vec -> vec
      end

    cond do
      # No current marginal (e.g. Perceive hasn't run). Nothing to roll forward.
      is_nil(q_now) ->
        {:ok, %{bundle: bundle}}

      # Bootstrap path: tick 0 has no prev_marginal yet. Seed it from q_now so
      # the next tick can compute the outer product q_now ⊗ q_prev. Without
      # this seed, the rotation never starts and DirichletUpdateB stays a
      # no-op forever (audit fix paired with C2 — the original code only
      # wrote prev_marginal in the full-update branch, which it could never
      # reach without a prior prev_marginal). Skip the alpha update on this
      # bootstrap tick by design.
      is_nil(q_prev) or is_nil(action) ->
        {:ok,
         %{
           bundle:
             bundle
             |> Map.put(:prev_marginal_state_belief, q_now)
             |> Map.put(:prev_action, chosen)
         }}

      true ->
        counts_map = Map.get(bundle, :dirichlet_b_counts, %{})
        b_action = Map.get(bundle.b, action)

        alpha_b =
          Context.with_agent_context(state, fn ->
            update_counts(
              Map.get(counts_map, action),
              b_action,
              alpha0,
              q_prev,
              q_now,
              eta,
              decay
            )
          end)

        new_b_action = renormalise_columns(alpha_b)
        new_b = Map.put(bundle.b, action, new_b_action)
        new_counts = Map.put(counts_map, action, alpha_b)

        {:ok,
         %{
           bundle:
             %{bundle | b: new_b}
             |> Map.put(:dirichlet_b_counts, new_counts)
             |> Map.put(:prev_marginal_state_belief, q_now)
             |> Map.put(:prev_action, chosen)
         }}
    end
  end

  defp update_counts(nil, b, alpha0, q_prev, q_now, eta, _decay) do
    # Seed from the existing B[a] (issue #8), not a uniform alpha0 matrix.
    seed = Enum.map(b, fn row -> Enum.map(row, &(alpha0 * &1)) end)
    apply_outer(seed, q_now, q_prev, eta)
  end

  defp update_counts(counts, _b, _alpha0, q_prev, q_now, eta, decay) do
    counts
    |> DirichletCounts.discount(decay)
    |> apply_outer(q_now, q_prev, eta)
  end

  # Inference floors a belief at about 1e-16, so no product is exactly zero. Counting that
  # dust would fill every zero of a sparse B after one update, and planning, which skips
  # zeros, would slow down with each action learned.
  @negligible 1.0e-12

  defp apply_outer(counts, q_next, q_prev, eta) do
    counts
    |> Enum.with_index()
    |> Enum.map(fn {row, s_next} ->
      qn = Enum.at(q_next, s_next, 0.0)

      row
      |> Enum.zip_with(q_prev, fn c, qp ->
        joint = qn * qp
        if joint < @negligible, do: c, else: c + eta * joint
      end)
    end)
  end

  defp renormalise_columns(alpha) do
    # Column sums once (issue #28 section 9: previously recomputed per entry, O(n^3)).
    sums = alpha |> Enum.zip_with(&Enum.sum/1)

    Enum.map(alpha, fn row ->
      Enum.zip_with(row, sums, fn x, col_sum -> x / max(col_sum, 1.0e-16) end)
    end)
  end
end
