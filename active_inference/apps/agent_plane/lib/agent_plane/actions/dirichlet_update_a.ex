defmodule AgentPlane.Actions.DirichletUpdateA do
  @moduledoc """
  Lego-uplift Phase H — online Dirichlet update to the A matrix (eq 7.10).

  After each observation + perception step:

      α_A[o, s] ← α_A[o, s] + η · q(s) · 𝟙[o]

  where `α_A` are the Dirichlet pseudo-counts, `q(s)` the posterior
  over hidden states, `η` the learning rate, and `𝟙[o]` the one-hot of
  the just-observed channel index.

  With `decay` γ < 1 (default 1.0 = no forgetting) the EXISTING counts are
  discounted before each update, `α_A ← γ·α_A + η · q(s) · 𝟙[o]`, so old evidence
  fades with an effective memory of about `1/(1-γ)` updates and the learner can
  track a changing world (issue #158). The first update seeds from the prior and is
  not discounted.

  The rebuilt A is then `A[o, s] = α_A[o, s] / Σ_o' α_A[o', s]` —
  column-stochastic, interpretable as Dirichlet means.

  ## Prior and gating (issue #7)

  The first update seeds the counts from the bundle's EXISTING likelihood,
  `α_A = prior_concentration · A` (no floor: an impossible outcome stays impossible;
  `DiscreteTime.inference_log_a/1` keeps E[ln A] finite for tiny counts, issue #317),
  so `prior_concentration` is the pseudo-count weight of the hand-built A (it used to be discarded for a uniform
  prior). The action is a no-op unless `bundle.learning_enabled` is true, which
  is also what makes inference use the expected log E[ln A].
  """

  use Jido.Action,
    name: "dirichlet_update_a",
    description: "Online Dirichlet update to A (eq 7.10).",
    schema: [
      prior_concentration: [type: :float, default: 1.0],
      learning_rate: [type: :float, default: 1.0],
      decay: [type: :float, default: 1.0]
    ]

  alias AgentPlane.Telemetry.Context

  @impl true
  def run(%{prior_concentration: alpha0, learning_rate: eta} = params, context) do
    state = context.state
    bundle = state.bundle
    decay = Map.get(params, :decay, 1.0)

    cond do
      err = params_error(alpha0, eta, decay) -> err
      Map.get(bundle, :learning_enabled, false) -> learn(state, bundle, alpha0, eta, decay)
      true -> {:ok, %{}}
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

  defp learn(state, bundle, alpha0, eta, decay) do
    a = bundle.a
    obs = List.last(state.obs_history) || List.duplicate(0.0, length(a))

    # Audit fix (external review C2, v1+v2): `marginal_state_belief` lives on
    # the agent's `state`, NOT on the `bundle`. The previous Map.get(bundle, ...)
    # fired the uniform fallback every call, reducing the Dirichlet update to
    # state-independent observation averaging. Reading from `state` lets the
    # update actually weight by the agent's current posterior.
    q_s =
      case state.marginal_state_belief do
        [] -> uniform(length(hd(a)))
        [_ | _] = vec -> vec
      end

    alpha_a =
      Context.with_agent_context(state, fn ->
        update_counts(Map.get(bundle, :dirichlet_a_counts), a, alpha0, obs, q_s, eta, decay)
      end)

    new_a = renormalise_columns(alpha_a)

    {:ok,
     %{
       bundle: %{bundle | a: new_a} |> Map.put(:dirichlet_a_counts, alpha_a)
     }}
  end

  defp update_counts(nil, a, alpha0, obs, q_s, eta, _decay) do
    # Seed from the existing A (issue #7), not a uniform alpha0 matrix.
    seed = Enum.map(a, fn row -> Enum.map(row, &(alpha0 * &1)) end)
    apply_outer(seed, obs, q_s, eta)
  end

  defp update_counts(counts, _a, _alpha0, obs, q_s, eta, decay),
    do: counts |> discount(decay) |> apply_outer(obs, q_s, eta)

  defp discount(counts, 1.0), do: counts
  defp discount(counts, g), do: Enum.map(counts, fn row -> Enum.map(row, &(&1 * g)) end)

  defp apply_outer(counts, obs, q_s, eta) do
    obs_t = List.to_tuple(obs)
    q_t = List.to_tuple(q_s)

    counts
    |> Enum.with_index()
    |> Enum.map(fn {row, o_idx} ->
      o = if o_idx < tuple_size(obs_t), do: elem(obs_t, o_idx), else: 0.0

      if o == 0.0 do
        row
      else
        row
        |> Enum.with_index()
        |> Enum.map(fn {c, s_idx} ->
          c + eta * o * if(s_idx < tuple_size(q_t), do: elem(q_t, s_idx), else: 0.0)
        end)
      end
    end)
  end

  defp renormalise_columns(alpha) do
    # Column sums once (issue #28 section 9: they were recomputed inside the innermost
    # loop, O(n_obs^2 * n_states)); now O(n_obs * n_states).
    sums = alpha |> Enum.zip_with(&Enum.sum/1)

    Enum.map(alpha, fn row ->
      Enum.zip_with(row, sums, fn x, col_sum -> x / max(col_sum, 1.0e-16) end)
    end)
  end

  defp uniform(n), do: List.duplicate(1.0 / max(n, 1), n)
end
