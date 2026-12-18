defmodule ActiveInferenceCore.DiscreteTime do
  @moduledoc """
  Discrete-time Active Inference — POMDP formulation.

  This module implements the algorithms grounded in the following equations
  from the registry:

    * `eq_4_5_pomdp_likelihood`          — A matrix
    * `eq_4_6_pomdp_prior_over_states`   — B^π and D
    * `eq_4_10_efe_linear_algebra`       — G_π linear-algebraic form
    * `eq_4_11_vfe_linear_algebra`       — F_π linear-algebraic form
    * `eq_4_13_state_belief_update`      — state-belief update
    * `eq_4_14_policy_posterior`         — policy posterior
    * `eq_B_5_gradient_descent_states`   — gradient-descent form
    * `eq_B_9_policy_posterior_update`   — canonical posterior with habit E
    * `eq_B_30_efe_per_time`             — per-time-step EFE summed

  The data structures are deliberately plain: vectors as lists, matrices as
  lists of row lists. See `ActiveInferenceCore.Math` for the primitive ops.

  ## Telemetry (plan §8.4)

  Every public function is wrapped in `:telemetry.span/3` under the shared
  event name `[:active_inference_core, :discrete_time, :call]`. Metadata
  carries `{fn: atom, arity: integer}`; the caller is expected to stash
  an agent/context map in `Process.get(:wm_telemetry_context)` for the
  forwarder in `AgentPlane.Telemetry.Bus` to pick up.

  The math module itself never reads the telemetry context — it is pure.

  ## Generative-model bundle

  A POMDP bundle has the shape:

      %{
        a: matrix,          # A — likelihood P(o|s) (rows: obs, cols: state)
        b: %{action => mat} # B_π — transitions P(s'|s) per action
        c: vector,          # C — log-preferences over observations (unnormalised)
        d: vector,          # D — initial-state prior (categorical)
        e: vector | nil,    # E — habit prior over policies; nil ⇒ uniform
        actions: [atom],    # action labels in a fixed order
        policies: [[atom]], # list of action sequences (one per policy)
        horizon: integer    # number of time-steps modelled per episode
      }

  The engine layer (`AgentPlane.ActiveInferenceAgent`) stores this bundle
  inside its agent state and never shares it with the world plane.

  ## Precision controls (optional)

  `:lookahead` (default 0) is how many steps beyond the plan are valued, see `cost_to_go/5`.

  Three optional bundle fields tune precision, each defaulting to the
  identity so an un-annotated bundle behaves exactly as before:

    * `softmax_temperature` — *policy precision*. Inverse temperature on the
      policy posterior σ((ln E − F − G) / T); see `choose_action/4`.
    * `gamma_a` — *sensory/likelihood precision*. Exponent on the columns of
      A; `> 1` sharpens (observations more diagnostic of state), `< 1`
      flattens (observations more ambiguous). See `apply_precision/1`.
    * `gamma_b` — *transition precision*. Exponent on the columns of every
      per-action B matrix; `> 1` sharpens the believed dynamics, `< 1`
      flattens them (less predictable transitions). See `apply_precision/1`.

  These are deliberately distinct knobs — precision is a family of controls,
  not a single scalar.
  """

  alias ActiveInferenceCore.Math, as: M

  # Plan §8.4 — the xref pass run during `mix test` doesn't always resolve
  # the `:telemetry` dep at the moment this module is compiled; silence the
  # benign "undefined" warning without disabling --warnings-as-errors.
  @compile {:no_warn_undefined, {:telemetry, :span, 3}}

  @typedoc "Per-policy belief tensor: list of state-belief vectors, one per τ."
  @type belief :: [M.vec()]

  @telemetry_event [:active_inference_core, :discrete_time, :call]

  # ---------------------------------------------------------------------------
  # Inference-path declaration (build gate #4)
  # ---------------------------------------------------------------------------

  @doc """
  The inference path this core implements — build gate #4 requires every
  implementation to *declare* one of the three recognised decompositions and
  not silently blend them.

  The DEFAULT is **`:marginal_message_passing`**: with the observation only at
  tau = 0 the posterior of tau = 0 is exactly `softmax(ln D + ln A[o])` (later slots
  carry no evidence, so nothing is sent back), later slots are the exact predictive
  `B s_prev`, and the VFE uses the matching marginal term `ln(B s_prev)`.

  **Why this supersedes the 2026-05-25 UNI path ruling** (which fixed the mean-field
  expected-log message `(ln B) s` in the update and the VFE): the user directed that the
  mean-field saturation be fixed properly rather than defended by that ruling (issue #28
  item 7). The echo of unobserved future slots through a near-identity B over-sharpens a
  factor the observation does not constrain (Birdsong `mode`: exact [0.154, 0.691, 0.154],
  mean-field [0.003, 0.995, 0.003]). On the PR-3 benchmark (merged tree, 36 configs) the
  exact path raises goal reaching from 0.222 to 0.444 (16 of 36) with localization 1.000
  (docs/PR3_RED_BENCHMARK.md, the latest tree; 0.556 was an earlier tree).

  The ruling's consistency requirement survives inside each path: a bundle can select
  `inference_path: :mean_field_vmp`, which keeps `(ln B) s` in BOTH the sweep and the VFE,
  and the two transition forms are never blended within one path (build gate #4).
  """
  @spec inference_path() :: :one_step_exact | :mean_field_vmp | :marginal_message_passing
  def inference_path, do: :marginal_message_passing

  # ---------------------------------------------------------------------------
  # eq_4_5_pomdp_likelihood — observation probabilities from state beliefs
  # ---------------------------------------------------------------------------

  @doc """
  Predicted outcome distribution `o^π_τ = A · s^π_τ` for a state-belief vector.
  (eq. 4.10 line 6 / B.28.)
  """
  @spec predict_obs(M.mat(), M.vec()) :: M.vec()
  def predict_obs(a, s) do
    with_span(:predict_obs, 2, fn -> M.matvec(a, s) end)
  end

  # ---------------------------------------------------------------------------
  # State-belief update — eq. 4.13 / B.5
  # ---------------------------------------------------------------------------

  @doc """
  Single gradient-descent step on the per-(policy, time) state belief.

  Implements eq. 4.13 / B.5.

      ε^π_τ = ln A · o_τ  +  ln B^π_τ · s^π_{τ-1}  +  ln B^π_{τ+1}^T · s^π_{τ+1}  −  ln s^π_τ
      v^π_τ ← v^π_τ + η · ε^π_τ
      s^π_τ = σ(v^π_τ)

  Arguments:

    * `s_prev` — `s^π_{τ-1}` or `nil` at τ=0 (then `D` is used by the caller).
    * `s_curr` — current `s^π_τ`.
    * `s_next` — `s^π_{τ+1}` or `nil` at horizon.
    * `obs` — categorical (one-hot) observation `o_τ` or `nil` if unobserved.
    * `a` — likelihood matrix A.
    * `b_curr` — transition matrix B^π_τ (unused at τ=0; pass any or `nil`).
    * `b_next` — transition matrix B^π_{τ+1} (unused at horizon; pass `nil`).
    * `step_size` — η, defaults to 1.0 (a full-step Bethe-style update).

  Returns the new `s^π_τ`.
  """
  @spec update_state_beliefs(
          M.vec() | nil,
          M.vec(),
          M.vec() | nil,
          M.vec() | nil,
          M.mat(),
          M.mat() | nil,
          M.mat() | nil,
          float()
        ) :: M.vec()
  def update_state_beliefs(s_prev, s_curr, s_next, obs, a, b_curr, b_next, step_size \\ 1.0) do
    with_span(:update_state_beliefs, 8, fn ->
      do_update_state_beliefs(s_prev, s_curr, s_next, obs, a, b_curr, b_next, step_size)
    end)
  end

  defp do_update_state_beliefs(s_prev, s_curr, s_next, obs, a, b_curr, b_next, step_size) do
    likelihood_msg =
      if is_nil(obs) do
        List.duplicate(0.0, length(s_curr))
      else
        M.matvec(M.transpose(M.log_eps_mat(a)), obs)
      end

    past_msg =
      if is_nil(s_prev) or is_nil(b_curr) do
        List.duplicate(0.0, length(s_curr))
      else
        M.matvec(M.log_eps_mat(b_curr), s_prev)
      end

    future_msg =
      if is_nil(s_next) or is_nil(b_next) do
        List.duplicate(0.0, length(s_curr))
      else
        M.matvec(M.transpose(M.log_eps_mat(b_next)), s_next)
      end

    log_s = M.log_eps(s_curr)

    eps = likelihood_msg |> M.add(past_msg) |> M.add(future_msg) |> M.sub(log_s)

    v_new = log_s |> M.add(M.scale(eps, step_size))
    M.softmax(v_new)
  end

  # Convergence tolerance shared by Perceive and Plan (issue #10): iterate until
  # no belief moves by more than this, capped by the caller's n_iters.
  @inference_tol 1.0e-6

  @doc "Convergence tolerance used by both Perceive and Plan inference (issue #10)."
  @spec inference_tol() :: float()
  def inference_tol, do: @inference_tol

  # One shared iteration CAP for every inference path (Perceive and Plan /
  # SophisticatedPlan), issue #146. The default exact path stops on `:tol` after one or
  # two passes, so the cap only matters on the optional mean-field path, where four
  # passes often did not converge. 64 passes still miss the fixed point in about 1% of
  # random 3-state models; such a sweep is flagged (`sweep_state_beliefs_with_stats/8`).
  @inference_max_iters 64

  @doc "Shared cap on state-sweep passes used by Perceive and Plan (issue #146)."
  @spec inference_max_iters() :: pos_integer()
  def inference_max_iters, do: @inference_max_iters

  @doc """
  Run `n_iters` sweeps of eq. 4.13 across all (policy, time) pairs.

  `beliefs` is a map `%{policy_index => belief()}` where each belief is a list
  of length `horizon + 1` (τ = 0..horizon) of state-belief vectors.

  `obs_history` is a list of one-hot observation vectors, length equal to the
  number of time-steps elapsed so far (which may be < horizon+1).
  """
  @spec sweep_state_beliefs(
          %{non_neg_integer() => belief()},
          [[atom]],
          map(),
          M.mat(),
          [M.vec()],
          M.vec(),
          pos_integer(),
          keyword()
        ) :: %{non_neg_integer() => belief()}
  # Default n_iters reduced from 8 → 3 after the A matrix jumped from
  # 4 obs to 64 obs (wall-signature localization). 3 mean-field sweeps
  # are enough for the belief to converge on a localized posterior
  # given sharp A; 8 was pegging per-step time past 30s at policy_depth 3.
  def sweep_state_beliefs(
        beliefs,
        policies,
        b_per_action,
        a,
        obs_history,
        d,
        n_iters \\ 3,
        opts \\ []
      ) do
    beliefs
    |> sweep_state_beliefs_with_stats(policies, b_per_action, a, obs_history, d, n_iters, opts)
    |> elem(0)
  end

  @doc """
  `sweep_state_beliefs/8` that also says how the sweep ended (issue #146):
  `%{passes: n, converged?: boolean, max_delta: float | nil}`. `converged?` is true
  when a pass changed no belief by more than `:tol` (the step size, not the distance
  to the fixed point); false when the cap was reached first, or when no `:tol` was
  given. The beliefs are exactly those `sweep_state_beliefs/8` returns.
  """
  @spec sweep_state_beliefs_with_stats(
          %{non_neg_integer() => belief()},
          [[atom]],
          map(),
          M.mat(),
          [M.vec()],
          M.vec(),
          non_neg_integer(),
          keyword()
        ) ::
          {%{non_neg_integer() => belief()},
           %{passes: non_neg_integer(), converged?: boolean(), max_delta: float() | nil}}
  def sweep_state_beliefs_with_stats(
        beliefs,
        policies,
        b_per_action,
        a,
        obs_history,
        d,
        n_iters,
        opts
      ) do
    with_span(
      :sweep_state_beliefs,
      7,
      fn ->
        do_sweep_state_beliefs(beliefs, policies, b_per_action, a, obs_history, d, n_iters, opts)
      end,
      Keyword.get(opts, :provenance)
    )
  end

  defp do_sweep_state_beliefs(beliefs, policies, b_per_action, a, obs_history, d, n_iters, opts) do
    # Hoist expensive matrix transforms out of the inner loop. The
    # sweep does n_iters × n_policies × horizon belief updates; each
    # one used to re-transpose log(A) and log-transform every B[a] on
    # the fly. For a 64×n_states A and 4 B matrices that was dominating
    # step time. Precompute once here and thread the cache down.
    #
    # When A is being *learned*, `opts[:ln_a]` carries the log-likelihood built
    # from the counts (`inference_log_a/1`). Absent it, log the fixed likelihood `a`.
    path = Keyword.get(opts, :inference_path, inference_path())

    # Issue #277: every incoming belief slot must match the model's state count (the sparse
    # products used to truncate a width-mismatched chain silently).
    Enum.each(beliefs, fn {_pi, chain} -> Enum.each(chain, &check_width!(&1, length(d))) end)

    {log_b_per_action, log_b_t_per_action, b_rows} =
      if path == :marginal_message_passing do
        # Exact path: only the raw sparse B rows (predictive B s) are needed.
        {%{}, %{}, Map.new(b_per_action, fn {k, m} -> {k, sparse_rows(m)} end)}
      else
        {Map.new(b_per_action, fn {k, m} -> {k, sparse_log(m)} end),
         Map.new(b_per_action, fn {k, m} -> {k, sparse_log(M.transpose(m))} end), %{}}
      end

    # Issue #141: the likelihood message ln A^T · o_0 depends only on the latest
    # observation, NOT on the policy or the pass — compute it once per sweep. For a
    # one-hot observation it is just the (log of the) matching row of A, so neither
    # the dense transpose of ln A nor a n_states x n_obs matvec is needed.
    ll0 =
      case List.last(obs_history) do
        nil ->
          nil

        o ->
          likelihood_message(a, Keyword.get(opts, :ln_a), o, Keyword.get(opts, :precision_vector))
      end

    cache = %{
      path: path,
      log_b: log_b_per_action,
      log_b_t: log_b_t_per_action,
      b_rows: b_rows,
      ll0: ll0
    }

    # Issue #10: `:tol` stops early once a full pass changes no belief by more
    # than `tol`, so Perceive and Plan (each given an iteration *cap*) land on
    # the same fixed point instead of an arbitrary iteration count. Without
    # `:tol` exactly `n_iters` passes run (back-compatible). `//1` keeps
    # n_iters = 0 from becoming the descending range [1, 0] (issue #28 item 4).
    tol = Keyword.get(opts, :tol)
    stats0 = %{passes: 0, converged?: false, max_delta: nil}

    Enum.reduce_while(1..n_iters//1, {beliefs, stats0}, fn _, {acc, stats} ->
      next =
        policies
        |> Enum.with_index()
        |> Enum.reduce(acc, fn {policy, pi}, acc2 ->
          chain = Map.fetch!(acc2, pi)
          new_chain = sweep_one_policy(chain, policy, b_per_action, a, obs_history, d, cache)
          Map.put(acc2, pi, new_chain)
        end)

      stats = %{stats | passes: stats.passes + 1}

      if tol do
        delta = max_belief_change(acc, next)
        stats = %{stats | max_delta: delta}

        if delta <= tol,
          do: {:halt, {next, %{stats | converged?: true}}},
          else: {:cont, {next, stats}}
      else
        {:cont, {next, stats}}
      end
    end)
  end

  @doc """
  Fingerprint of everything a state sweep reads (issue #146): A and B (after
  precision), the learned log-likelihood, the prior, policies, horizon, the precision
  vector, the inference path and the latest observation. Not C: the chains do not
  depend on it. Perceive stamps its sweep with it; Plan scores Perceive's chains
  as they are only when its own fingerprint matches.
  """
  @spec inference_fingerprint(map(), M.mat() | nil, M.vec(), [M.vec()]) :: non_neg_integer()
  def inference_fingerprint(model, ln_a, prior, obs_history) do
    :erlang.phash2(
      {model.a, model.b, ln_a, prior, model.policies, Map.get(model, :horizon),
       Map.get(model, :precision_vector), Map.get(model, :inference_path, inference_path()),
       List.last(obs_history)},
      4_294_967_296
    )
  end

  # Sparse representation of ln B (issue #141). `M.log_eps` floors ln 0 at the constant
  # `c = ln eps`, so ln B = c·1·1^T + Δ with Δ nonzero only where B > eps. Then
  # (ln B) s = c·Σs + Δ s — exact, but O(nnz(B)) instead of O(n²) (the meadow B
  # matrices are overwhelmingly zeros).
  defp sparse_log(m) do
    c = hd(M.log_eps([0.0]))
    width = matrix_width!(m)

    # Entries at or below the floor contribute exactly c, so they are skipped without
    # taking a log (the same 1.0e-16 floor `Math.log_eps/1` uses).
    rows =
      Enum.map(m, fn row ->
        for {x, j} <- Enum.with_index(row), nonneg!(x) > 1.0e-16, do: {j, :math.log(x) - c}
      end)

    %{c: c, rows: rows, width: width}
  end

  # Same guard as `Math.log_eps/1` (issue #276): the sparse path must not turn a corrupted
  # (negative) probability into a valid-looking message.
  defp nonneg!(x) do
    if x < -1.0e-9, do: raise(ArgumentError, "log_eps: negative probability #{x}")
    x
  end

  # Rectangular matrix width (issue #277); a ragged matrix is an error, not a truncation.
  defp matrix_width!([]), do: 0

  defp matrix_width!([first | _] = m) do
    w = length(first)

    unless Enum.all?(m, &(length(&1) == w)),
      do: raise(ArgumentError, "matrix rows must have equal width")

    w
  end

  defp check_width!(s, width) do
    if length(s) != width do
      raise ArgumentError,
            "belief width #{length(s)} does not match the model's state count #{width}"
    end

    :ok
  end

  # Raw sparse rows of a probability matrix: [{col, value}] for the non-zero entries.
  defp sparse_rows(m) do
    width = matrix_width!(m)

    {width,
     Enum.map(m, fn row ->
       for {x, j} <- Enum.with_index(row), nonneg!(x) > 0.0, do: {j, x}
     end)}
  end

  defp rows_mv({width, rows}, s) do
    check_width!(s, width)
    st = List.to_tuple(s)

    Enum.map(rows, fn row ->
      Enum.reduce(row, 0.0, fn {j, v}, acc -> acc + v * elem(st, j) end)
    end)
  end

  defp sparse_mv(%{c: c, rows: rows, width: width}, s) do
    check_width!(s, width)
    base = c * Enum.sum(s)
    st = List.to_tuple(s)

    Enum.map(rows, fn row ->
      Enum.reduce(row, base, fn {j, v}, acc -> acc + v * elem(st, j) end)
    end)
  end

  # Likelihood (accuracy) message  (ln A)^T o  for the latest observation, optionally
  # weighted per observation by `precision` (the bundle's `:precision_vector`, issue
  # #28 §6). One-hot observations take a fast path: the message is the matching row
  # of ln A (times that observation's precision) — O(n_states), not O(n_obs·n_states).
  # `ln_a` is the learned log-likelihood (`inference_log_a/1`) when A is being learned, else nil.
  defp likelihood_message(a, ln_a, obs, precision) do
    source = ln_a || a

    # Issue #277: a missing / short likelihood must raise, never silently disable the
    # observation (the dense path raised on the equal-length check).
    unless is_list(source) and length(source) == length(obs) and source != [] do
      raise ArgumentError,
            "likelihood has #{if(is_list(source), do: length(source), else: 0)} observation " <>
              "rows but the observation vector has #{length(obs)} entries"
    end

    case one_hot_index(obs) do
      {i, x} ->
        row = if ln_a, do: Enum.at(ln_a, i), else: M.log_eps(Enum.at(a, i))
        w = x * precision_at(precision, i)
        if w == 1.0, do: row, else: M.scale(row, w)

      nil ->
        weighted =
          if precision,
            do: Enum.zip_with(obs, precision, &(&1 * &2)),
            else: obs

        M.matvec(M.transpose(ln_a || M.log_eps_mat(a)), weighted)
    end
  end

  defp precision_at(nil, _i), do: 1.0
  defp precision_at(precision, i), do: Enum.at(precision, i, 1.0)

  # `{index, value}` when exactly one entry of `obs` is non-zero, else nil.
  defp one_hot_index(obs) do
    case for({x, i} <- Enum.with_index(obs), x != 0.0, do: {i, x}) do
      [{_, _} = hit] -> hit
      _ -> nil
    end
  end

  defp max_belief_change(before, after_) do
    for {pi, chain} <- after_,
        {s_new, s_old} <- Enum.zip(chain, Map.fetch!(before, pi)),
        {x, y} <- Enum.zip(s_new, s_old),
        reduce: 0.0 do
      acc -> max(acc, abs(x - y))
    end
  end

  # Exact filtering path (`:marginal_message_passing`, issue #28 item 7). With the observation
  # only at tau = 0, the posterior of tau = 0 is exactly softmax(ln D + ln A[o]) — messages from
  # later slots carry no evidence and are NOT sent back — and every later slot is the exact
  # predictive B s_prev (no softmax-of-expected-log sharpening). One pass is the fixed point.
  defp sweep_one_policy(
         chain,
         policy,
         _b_per_action,
         _a,
         obs_history,
         d,
         %{path: :marginal_message_passing} = cache
       ) do
    len = length(chain)
    s0_prior = M.log_eps(d)

    s0 =
      case List.last(obs_history) do
        nil -> M.softmax(s0_prior)
        _ -> M.softmax(M.add(s0_prior, cache.ll0))
      end

    Enum.reduce(1..(len - 1)//1, [s0], fn tau, acc ->
      action = policy_action(policy, tau - 1)
      next = rows_mv(Map.fetch!(cache.b_rows, action), hd(acc)) |> M.normalise()
      [next | acc]
    end)
    |> Enum.reverse()
  end

  defp sweep_one_policy(chain, policy, _b_per_action, a, obs_history, d, cache) do
    len = length(chain)

    _ = a

    last_obs = List.last(obs_history)
    obs_window = [last_obs | List.duplicate(nil, len - 1)]

    # Issue #147: Gauss-Seidel. Each slot is updated from the NEWEST neighbours
    # (the already-updated s_{τ-1} of this pass, the previous pass's s_{τ+1}), which
    # makes the sweep an exact coordinate-ascent step on the VFE: F never rises
    # and a fixed point is reached. The old comprehension read every neighbour from
    # the pre-sweep chain (Jacobi), which 2-cycles or diverges.
    Enum.reduce(0..(len - 1), chain, fn tau, cur ->
      s_prev = if tau == 0, do: nil, else: Enum.at(cur, tau - 1)
      s_curr = Enum.at(cur, tau)
      s_next = if tau == len - 1, do: nil, else: Enum.at(cur, tau + 1)
      obs = Enum.at(obs_window, tau)

      likelihood_msg =
        cond do
          is_nil(obs) -> nil
          tau == 0 -> cache.ll0
          true -> nil
        end

      log_b_curr =
        if tau == 0 do
          nil
        else
          action = policy_action(policy, tau - 1)

          Map.get(cache.log_b, action)
        end

      log_b_t_next =
        if tau == len - 1 do
          nil
        else
          action = policy_action(policy, tau)

          Map.get(cache.log_b_t, action)
        end

      # Issue #4: at tau = 0 the prior message is ln D (the same term the VFE
      # uses at tau = 0), not zero. Dropping it made D inert and the sweep
      # disagree with the reported free energy.
      ln_prior = if tau == 0, do: M.log_eps(d)

      new_slot =
        do_update_state_beliefs_cached(
          s_prev,
          s_curr,
          s_next,
          likelihood_msg,
          log_b_curr,
          log_b_t_next,
          1.0,
          ln_prior
        )

      List.replace_at(cur, tau, new_slot)
    end)
  end

  # Cached variant of do_update_state_beliefs — takes already-log'd A
  # and B matrices so the inner loop avoids redundant transforms.
  defp do_update_state_beliefs_cached(
         s_prev,
         s_curr,
         s_next,
         likelihood_msg,
         log_b_curr,
         log_b_t_next,
         step_size,
         ln_prior
       ) do
    likelihood_msg = likelihood_msg || List.duplicate(0.0, length(s_curr))

    past_msg =
      cond do
        not is_nil(ln_prior) -> ln_prior
        is_nil(s_prev) or is_nil(log_b_curr) -> List.duplicate(0.0, length(s_curr))
        true -> sparse_mv(log_b_curr, s_prev)
      end

    future_msg =
      if is_nil(s_next) or is_nil(log_b_t_next),
        do: List.duplicate(0.0, length(s_curr)),
        else: sparse_mv(log_b_t_next, s_next)

    log_s = M.log_eps(s_curr)

    eps = likelihood_msg |> M.add(past_msg) |> M.add(future_msg) |> M.sub(log_s)
    v_new = log_s |> M.add(M.scale(eps, step_size))
    M.softmax(v_new)
  end

  # ---------------------------------------------------------------------------
  # Variational free energy — eq. 4.11 / B.4
  # ---------------------------------------------------------------------------

  @doc """
  Compute F_π = Σ_τ F_{πτ} for one policy given its belief chain.

      F_{πτ} = s^π_τ · ( ln s^π_τ − (ln A) · o_τ − (ln B^π_τ) s^π_{τ-1} )

  The transition term depends on the inference path (never blended): on
  `:mean_field_vmp` it is the **expected log** `(ln B) s` — consistent with the eq. 4.13
  update message; on the default `:marginal_message_passing` it is the marginal
  `ln(B s_prev)`, which is zero-KL for the exact predictive slots. At τ=0, `ln D` replaces
  the transition prior.
  """
  @spec variational_free_energy(belief(), [atom], map(), M.mat(), [M.vec()], M.vec(), keyword()) ::
          float()
  def variational_free_energy(chain, policy, b_per_action, a, obs_history, d, opts \\ []) do
    with_span(
      :variational_free_energy,
      6,
      fn ->
        do_variational_free_energy(chain, policy, b_per_action, a, obs_history, d, opts)
      end,
      Keyword.get(opts, :provenance)
    )
  end

  defp do_variational_free_energy(chain, policy, b_per_action, a, obs_history, d, opts) do
    # Same receding-horizon semantics as sweep_one_policy: only the
    # latest observation anchors chain[0]; future τ slots have no
    # likelihood term (nil obs).
    last_obs = List.last(obs_history)
    obs_window = [last_obs | List.duplicate(nil, length(chain) - 1)]

    # Use the learned log-likelihood when supplied (must match the
    # sweep's accuracy term), else ln of the fixed likelihood. Hoisted out
    # of the τ-loop — the transpose is constant across the chain.
    # Issue #141: callers evaluating many policies pass the tau = 0 likelihood
    # message once as `:ll0` (it is policy independent) so the dense
    # transpose + matvec over n_obs happens once, not per policy.
    ll0 =
      Keyword.get(opts, :ll0) ||
        case last_obs do
          nil ->
            nil

          o ->
            likelihood_message(
              a,
              Keyword.get(opts, :ln_a),
              o,
              Keyword.get(opts, :precision_vector)
            )
        end

    chain
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {s_tau, tau}, acc ->
      log_s = M.log_eps(s_tau)

      log_likelihood =
        case Enum.at(obs_window, tau) do
          nil -> List.duplicate(0.0, length(s_tau))
          _ when tau == 0 -> ll0
        end

      log_prior =
        if tau == 0 do
          M.log_eps(d)
        else
          action = policy_action(policy, tau - 1)
          b = Map.fetch!(b_per_action, action)
          s_prev = Enum.at(chain, tau - 1)

          if Keyword.get(opts, :inference_path, inference_path()) == :marginal_message_passing do
            # Default (exact) path: the marginal prior ln(B s_prev), so
            # KL[s_tau || B s_prev] = 0 for the exact predictive slots. Not blended with
            # the mean-field term (build gate #4); supersedes the 2026-05-25 ruling's
            # mean-field default, see `inference_path/0`.
            rows =
              case Keyword.get(opts, :b_rows) do
                nil -> sparse_rows(b)
                cached -> Map.fetch!(cached, action)
              end

            M.log_eps(rows_mv(rows, s_prev))
          else
            # Mean-field path (UNI ruling 2026-05-25, kept for this path): the VFE transition
            # term is the EXPECTED log (ln B) s — the same message the eq-4.13 update uses —
            # NOT ln(B s); mixing the forms would blend a marginal/Bethe term into the
            # mean-field path (build-gate #4 forbids the blend).
            case Keyword.get(opts, :sparse_log_b) do
              nil -> M.matvec(M.log_eps_mat(b), s_prev)
              cached -> sparse_mv(Map.fetch!(cached, action), s_prev)
            end
          end
        end

      contribution =
        s_tau
        |> M.dot(M.sub(log_s, M.add(log_likelihood, log_prior)))

      acc + contribution
    end)
  end

  @doc """
  F_exact: the same functional as `variational_free_energy/7`, with every log exact
  (`Math.log_exact/1`) instead of floored at 1e-16 (issue #50). Report-only: it never
  enters the policy posterior, G or any decision.

  For any belief q it equals KL[q || p(s|o)] - ln p(o), so it is never below
  -ln p(o) on the default (exact) path, whatever posterior the engine reached. An exact
  zero contributes the finite stand-in ln 0 = -744.44. On the mean-field path the
  transition term is the expected log (ln B)s, so where B has exact zeros that
  stand-in appears there too; the floored F (the objective) is what the update minimises.

  Options as for `variational_free_energy/7`; `:ll0_exact` passes a precomputed exact
  tau = 0 likelihood message.
  """
  @spec variational_free_energy_exact(
          belief(),
          [atom],
          map(),
          M.mat(),
          [M.vec()],
          M.vec(),
          keyword()
        ) ::
          float()
  def variational_free_energy_exact(chain, policy, b_per_action, a, obs_history, d, opts \\ []) do
    with_span(
      :variational_free_energy_exact,
      6,
      fn ->
        do_variational_free_energy_exact(chain, policy, b_per_action, a, obs_history, d, opts)
      end,
      Keyword.get(opts, :provenance)
    )
  end

  defp do_variational_free_energy_exact(chain, policy, b_per_action, a, obs_history, d, opts) do
    last_obs = List.last(obs_history)
    path = Keyword.get(opts, :inference_path, inference_path())

    ll0 =
      Keyword.get(opts, :ll0_exact) ||
        case last_obs do
          nil ->
            nil

          o ->
            likelihood_message_exact(
              a,
              Keyword.get(opts, :ln_a),
              o,
              Keyword.get(opts, :precision_vector)
            )
        end

    chain
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {s_tau, tau}, acc ->
      log_likelihood =
        if tau == 0 and ll0 != nil, do: ll0, else: List.duplicate(0.0, length(s_tau))

      log_prior =
        if tau == 0 do
          M.log_exact(d)
        else
          action = policy_action(policy, tau - 1)
          b = Map.fetch!(b_per_action, action)
          s_prev = Enum.at(chain, tau - 1)

          if path == :marginal_message_passing do
            # B s_prev as the floored F computes it (sparse rows, shared with the
            # planner's cache), so F_exact adds no dense projection per policy.
            rows =
              case Keyword.get(opts, :b_rows) do
                nil -> sparse_rows(b)
                cached -> Map.fetch!(cached, action)
              end

            M.log_exact(rows_mv(rows, s_prev))
          else
            M.matvec(M.log_exact_mat(b), s_prev)
          end
        end

      acc + M.dot(s_tau, M.sub(M.log_exact(s_tau), M.add(log_likelihood, log_prior)))
    end)
  end

  # `likelihood_message/4` with exact logs (issue #50); a learned log-likelihood is used
  # as it is.
  defp likelihood_message_exact(a, ln_a, obs, precision) do
    case one_hot_index(obs) do
      {i, x} ->
        row = if ln_a, do: Enum.at(ln_a, i), else: M.log_exact(Enum.at(a, i))
        w = x * precision_at(precision, i)
        if w == 1.0, do: row, else: M.scale(row, w)

      nil ->
        weighted =
          if precision,
            do: Enum.zip_with(obs, precision, &(&1 * &2)),
            else: obs

        M.matvec(M.transpose(ln_a || M.log_exact_mat(a)), weighted)
    end
  end

  @doc """
  ln E for the habit prior over policies (issue #50): exact, so E = 1e-30 acts as
  1e-30 (it used to be floored to 1e-16). E is a prior over policies, not a cost.
  Policies with E = 0 are excluded by the callers. Shared by `policy_posterior/4` and
  `AgentPlane.Actions.SophisticatedPlan`.
  """
  @spec log_habit(M.vec()) :: M.vec()
  def log_habit(e) when is_list(e), do: M.log_exact(e)

  # ---------------------------------------------------------------------------
  # Expected free energy — eq. 4.10 / B.30
  # ---------------------------------------------------------------------------

  @doc """
  Compute G_π = Σ_τ G_{πτ} where
      G_{πτ} = H · s^π_τ + o^π_τ · ( ln o^π_τ − ln C_τ ).

  Only the "future" portion of the belief chain contributes (τ > t_now),
  since G measures prospective value. Pass `t_now = -1` to sum from τ=0.

  `c_log` is `ln C`. `C` is assumed constant over time when a single vector
  is supplied; to vary C by τ, pass a list-of-vectors `c_log_per_tau`.
  """
  @spec expected_free_energy(belief(), M.mat(), M.vec() | [M.vec()], integer(), keyword()) :: %{
          total: float(),
          per_tau: [float()],
          ambiguity_per_tau: [float()],
          risk_per_tau: [float()]
        }
  def expected_free_energy(chain, a, c_log, t_now \\ -1, opts \\ []) do
    with_span(
      :expected_free_energy,
      4,
      fn ->
        do_expected_free_energy(chain, a, c_log, t_now, opts)
      end,
      Keyword.get(opts, :provenance)
    )
  end

  defp do_expected_free_energy(chain, a, c_log, t_now, opts) do
    # Build gate #5 / capstone ablation 2: the ambiguity (information) term can
    # be switched off to prove the epistemic drive matters. Default keeps it on
    # so every existing caller computes the full risk + ambiguity EFE.
    include_ambiguity = Keyword.get(opts, :ambiguity, true)
    h = Keyword.get(opts, :ambiguity_h) || M.ambiguity_vector(a)
    terms = Keyword.get(opts, :terms, %{})

    c_log_per_tau =
      case c_log do
        [h1 | _] = list when is_list(h1) -> list
        vec when is_list(vec) -> List.duplicate(vec, length(chain))
      end

    chain
    |> Enum.with_index()
    |> Enum.reduce(
      %{total: 0.0, per_tau: [], ambiguity_per_tau: [], risk_per_tau: []},
      fn {s_tau, tau}, acc ->
        if tau <= t_now do
          acc
        else
          {ambiguity, risk} =
            Map.get_lazy(terms, {preference_index(c_log, tau), s_tau}, fn ->
              c_tau = Enum.at(c_log_per_tau, min(tau, length(c_log_per_tau) - 1))
              efe_terms(s_tau, a, h, c_tau, include_ambiguity)
            end)

          g_tau = ambiguity + risk

          %{
            total: acc.total + g_tau,
            per_tau: acc.per_tau ++ [g_tau],
            ambiguity_per_tau: acc.ambiguity_per_tau ++ [ambiguity],
            risk_per_tau: acc.risk_per_tau ++ [risk]
          }
        end
      end
    )
  end

  # Ambiguity and risk of one predicted belief. Calls the inner math directly: a
  # predict_obs span for every (policy × τ) cell would drown the event stream.
  defp efe_terms(s, a, h, c_tau, include_ambiguity) do
    o_pi = M.matvec(a, s)

    # Issue #322: a C longer than the observation set used to be truncated silently.
    unless length(c_tau) == length(o_pi) do
      raise ArgumentError,
            "expected_free_energy: C has #{length(c_tau)} entries for #{length(o_pi)} observations"
    end

    ambiguity = if include_ambiguity, do: M.dot(h, s), else: 0.0
    {ambiguity, M.dot(o_pi, M.sub(M.log_eps(o_pi), c_tau))}
  end

  # Which preference vector applies at τ: a single C is the same at every τ.
  defp preference_index([first | _] = per_tau, tau) when is_list(first),
    do: min(tau, length(per_tau) - 1)

  defp preference_index(_vec, _tau), do: 0

  # Policies that share a prefix share predicted beliefs, so the exhaustive planner
  # needs each distinct (C_τ, s_τ) pair only once, not once per policy.
  defp shared_efe_terms(beliefs, a, h, c_log, t_now, include_ambiguity) do
    keys =
      for {_pi, chain} <- beliefs,
          {s, tau} <- Enum.with_index(chain),
          tau > t_now,
          uniq: true,
          do: {preference_index(c_log, tau), s}

    Map.new(keys, fn {i, s} = key ->
      c_tau =
        case c_log do
          [first | _] when is_list(first) -> Enum.at(c_log, i)
          vec -> vec
        end

      {key, efe_terms(s, a, h, c_tau, include_ambiguity)}
    end)
  end

  # ---------------------------------------------------------------------------
  # Beyond the plan — the expected free energy still to come
  # ---------------------------------------------------------------------------

  @doc """
  The expected free energy still to come from each hidden state, for 0..`n` more steps.

  Returns `[V_0, V_1, ..., V_n]`, vectors over states, by the backward recursion

      V_0(s) = 0
      V_k(s) = min_a Σ_s' B_a[s', s] · ( g(s') + γ · V_{k-1}(s') )
      g(s)   = −Σ_o A[o, s] · ln C[o]  = H[P(o|s)] + KL[P(o|s) || C]

  where `g(s)` is the one-step EFE of being in `s` for certain.

  ## Why

  A plan of depth T that cannot reach a preferred observation is scored only by what it meets
  on the way, so all such plans look alike and the agent wanders. `q(s_T) · V_k` values the
  belief the plan ends in. It is the same G, not an added reward: with a flat C, `V` is the
  same for every state (unless `:ambiguity` is switched off).

  ## What it leaves out

  Only preferences are counted beyond the plan, not information. For a belief `q` the exact
  one-step G is `q · g − I(s; o)`, and `V` drops the information gain `I`; for a learned A it
  also drops the novelty in the Dirichlet-expected entropy, which frozen counts would credit
  again at every step. `V` picks the best action per state, as if the state became known for
  free at the end of the plan, so it is not the sophisticated-inference recursion over
  imagined observations.

  **This can stall an agent that must find something out first.** When the plan is too short
  to both fetch a cue and use it, ending uninformed looks as good as ending informed, and
  the agent may stay put where it would have gone to look without look-ahead. Plans long
  enough to use what they learn are not affected. The mazes here do not need this: their
  walls and goal are known and the agent's place shows as it walks.

  Options: `:ambiguity` (default true; false drops H, as `:efe_ambiguity` does for the plan)
  and `:discount` γ (default 1.0). A list of C vectors is read at its last entry, the one
  that applies beyond the plan.
  """
  @spec cost_to_go(M.mat(), map(), M.vec() | [M.vec()], non_neg_integer(), keyword()) ::
          [M.vec()]
  def cost_to_go(a, b_per_action, c_log, n, opts \\ []) do
    with_span(:cost_to_go, 5, fn -> do_cost_to_go(a, b_per_action, c_log, n, opts) end)
  end

  defp do_cost_to_go(a, b_per_action, c_log, n, opts) do
    discount = Keyword.get(opts, :discount, 1.0)
    c = if is_list(hd(c_log)), do: List.last(c_log), else: c_log
    zero = List.duplicate(0.0, length(hd(a)))

    g = state_efe(a, c, zero, Keyword.get(opts, :ambiguity, true))
    b_t = for {_action, m} <- b_per_action, do: sparse_rows(M.transpose(m))

    if(n > 0, do: 1..n, else: [])
    |> Enum.scan(zero, fn _, v ->
      ahead = Enum.zip_with(g, v, &(&1 + discount * &2))
      b_t |> Enum.map(&rows_mv(&1, ahead)) |> Enum.zip_with(&Enum.min/1)
    end)
    |> then(&[zero | &1])
  end

  # One-step EFE of each state known for certain: −A_s · ln C, or only its KL part.
  defp state_efe(a, c, zero, ambiguity?) do
    a
    |> Enum.zip(c)
    |> Enum.reduce(zero, fn {row, c_o}, acc ->
      Enum.zip_with(row, acc, fn
        p, g when ambiguity? -> g - p * c_o
        p, g when p > 0.0 -> g + p * (:math.log(max(p, 1.0e-16)) - c_o)
        _, g -> g
      end)
    end)
  end

  # ---------------------------------------------------------------------------
  # Policy posterior — eq. 4.14 / B.9
  # ---------------------------------------------------------------------------

  @doc """
  Compute posterior over policies.

      π = σ( ln E  −  F  −  γ·G )          (optionally tempered: ÷ T)

  The canonical eq. 4.14 / B.9 form is `σ(ln E − F − G)`. Two optional knobs
  refine it, both defaulting to the identity so an un-annotated call is exactly
  the textbook form:

    * `:gamma` — **policy precision γ on the EFE term G** (the curriculum spec's
      γ in `σ(ln E − γ G − F)`). `γ > 1` sharpens the posterior toward low-G
      policies (more decisive); `γ < 1` flattens it. This is distinct from the
      `:gamma_a` / `:gamma_b` sensory/transition precision applied to A and B
      columns in `apply_precision/1`.
    * `:temperature` — global inverse-temperature T on the whole exponent,
      `σ((ln E − F − γG) / T)`; `T = 1` recovers the untempered form.

  * `f_vec` — per-policy VFE.
  * `g_vec` — per-policy EFE.
  * `e_vec` — habit prior (pass `nil` for uniform).
  * `opts` — `[gamma: float(), temperature: float()]`.
  """
  @spec policy_posterior([float()], [float()], M.vec() | nil, keyword()) :: M.vec()
  def policy_posterior(f_vec, g_vec, e_vec \\ nil, opts \\ []) do
    with_span(
      :policy_posterior,
      3,
      fn ->
        do_policy_posterior(f_vec, g_vec, e_vec, opts)
      end,
      Keyword.get(opts, :provenance)
    )
  end

  defp do_policy_posterior(f_vec, g_vec, e_vec, opts) do
    gamma = Keyword.get(opts, :gamma, 1.0)
    temperature = Keyword.get(opts, :temperature, 1.0)

    if temperature <= 0 do
      raise ArgumentError, "policy_posterior: temperature must be > 0, got #{temperature}"
    end

    # A policy with habit prior E_i <= 0 is impossible: exclude it from the
    # softmax instead of flooring ln E at -36.8, which a large enough -G could
    # still overcome (issue #50). If *every* prior is zero, fall back to flat.
    allowed =
      case e_vec do
        nil ->
          List.duplicate(true, length(f_vec))

        list ->
          flags = Enum.map(list, &(&1 > 0.0))
          if Enum.any?(flags), do: flags, else: List.duplicate(true, length(f_vec))
      end

    log_e =
      case e_vec do
        nil -> List.duplicate(0.0, length(f_vec))
        list -> log_habit(list)
      end

    neg_f = Enum.map(f_vec, &(-&1))
    # γ multiplies G only — the spec's policy precision placement σ(ln E − γG − F).
    neg_gamma_g = Enum.map(g_vec, &(-gamma * &1))
    t = max(temperature, 1.0e-6)

    logits =
      log_e
      |> M.add(neg_f)
      |> M.add(neg_gamma_g)
      |> Enum.map(&(&1 / t))

    kept = for {l, true} <- Enum.zip(logits, allowed), do: l
    probs = M.softmax(kept)

    {out, _} =
      Enum.map_reduce(allowed, probs, fn
        true, [p | rest] -> {p, rest}
        false, rest -> {0.0, rest}
      end)

    out
  end

  # ---------------------------------------------------------------------------
  # Precision weighting — sensory (γ_A) and transition (γ_B) precision
  # ---------------------------------------------------------------------------

  @doc """
  Return `bundle` with its A and B matrices precision-weighted.

  Reads two optional bundle fields, both defaulting to `1.0` (identity):

    * `:gamma_a` — sensory/likelihood precision, applied to the columns of A.
    * `:gamma_b` — transition precision, applied to the columns of every
      per-action B matrix.

  `choose_action/4` calls this internally, so callers normally just set
  `:gamma_a` / `:gamma_b` on the bundle rather than calling this directly.
  See `ActiveInferenceCore.Math.precision_weight/2` — note in particular that
  a deterministic transition column is invariant under `:gamma_b`.
  """
  @spec apply_precision(map()) :: map()
  def apply_precision(bundle) do
    with_span(:apply_precision, 1, fn -> do_apply_precision(bundle) end, provenance_of(bundle))
  end

  defp do_apply_precision(bundle) do
    gamma_a = Map.get(bundle, :gamma_a, 1.0)
    gamma_b = Map.get(bundle, :gamma_b, 1.0)

    bundle
    |> Map.update!(:a, &M.precision_weight(&1, gamma_a))
    |> Map.update!(:b, fn b_per_action ->
      Map.new(b_per_action, fn {action, mat} ->
        {action, M.precision_weight(mat, gamma_b)}
      end)
    end)
  end

  # ---------------------------------------------------------------------------
  # Learned-likelihood inference: ln E[A] from the Dirichlet counts
  # ---------------------------------------------------------------------------

  @doc """
  Return the log-likelihood matrix to use for **inference**, given a bundle.

  When the bundle is actively learning A — `:learning_enabled` is true and live
  Dirichlet counts `:dirichlet_a_counts` are present — this is the log of the
  posterior mean of A,

      ln E[A_ij] = ln(α_ij / Σ_k α_kj),

  with `gamma_a` precision applied. Otherwise returns `nil`, signalling callers to
  log the fixed `bundle.a` as usual.

  ## Which log, and what F then means (issue #317, owner decision)

  The counts learn (eq 7.10); inference plugs in θ = E[θ].
  The exact expected log under the Dirichlet posterior is
  `E[ln A] = ψ(α) − ψ(Σα)` (`Math.dirichlet_expected_log/1`), but at pseudo-counts
  far below 1, which a designed likelihood seeded at concentration ~1 has, it is
  about −1/α and lets one observation override the model.

  A free energy computed with this matrix is therefore the VFE of q(s) **given**
  θ = E[θ]. It is not the VFE of q(s)q(θ), has no parameter complexity term, and
  must not be used to compare models or structures; that needs the digamma form.
  Nothing in this code base does such a comparison with it: F ranks one agent's
  own policies, which share θ.

  Pass the result as `ln_a:` to `sweep_state_beliefs/8` and
  `variational_free_energy/7` so the state-update accuracy term and the VFE
  accuracy term stay on one model.
  """
  @spec inference_log_a(map()) :: M.mat() | nil
  def inference_log_a(bundle) do
    if Map.get(bundle, :learning_enabled, false) do
      case Map.get(bundle, :dirichlet_a_counts) do
        nil ->
          nil

        counts ->
          # Same order as the fixed likelihood (precision-weight, then log), so
          # exact zeros infer alike before and after learning starts, at any gamma_a.
          counts
          |> column_mean()
          |> M.precision_weight(Map.get(bundle, :gamma_a, 1.0))
          |> M.log_eps_mat()
      end
    end
  end

  # Column-normalise the counts.
  defp column_mean(counts) do
    counts
    |> M.transpose()
    |> Enum.map(fn col ->
      total = max(Enum.sum(col), 1.0e-16)
      Enum.map(col, &(&1 / total))
    end)
    |> M.transpose()
  end

  # ---------------------------------------------------------------------------
  # End-to-end: select an action from the current belief state
  # ---------------------------------------------------------------------------

  @doc """
  Run one full inference + planning step and return the action to execute next.

  Inputs:
    * `bundle` — generative-model bundle (see module docstring).
    * `beliefs` — current `%{policy_index => belief()}`.
    * `obs_history` — list of one-hot observation vectors so far (length T+1).
    * `t_now` — current 0-based time-step, i.e. the last τ that was observed.

  Returns:
      %{
        action: atom,
        policy_posterior: vec,
        f: [float],
        g: [float],
        beliefs: updated beliefs,
        telemetry: %{...}
      }
  """
  @spec choose_action(map(), %{non_neg_integer() => belief()}, [M.vec()], integer()) :: map()
  def choose_action(bundle, beliefs, obs_history, t_now),
    do: choose_action(bundle, beliefs, obs_history, t_now, [])

  @doc """
  `choose_action/4` with options (issue #146):

    * `warm: :resweep` (the default) -- sweep the incoming chains as before.
    * `warm: {:scored_as_is, stamp}` -- score the incoming chains WITHOUT a further
      sweep. Callers pass it only when the chains are Perceive's, for this very model
      and observation, and that sweep converged (`stamp.converged?`); see
      `AgentPlane.Actions.Plan`. Ignored on a cold start (no chains).

  The result's `:telemetry` says which ran (`sweep: %{mode, passes, converged?}`), and
  `:f_exact` carries the report-only F_exact per policy (issue #50).
  """
  @spec choose_action(map(), %{non_neg_integer() => belief()}, [M.vec()], integer(), keyword()) ::
          map()
  def choose_action(bundle, beliefs, obs_history, t_now, opts) do
    with_span(
      :choose_action,
      4,
      fn ->
        do_choose_action(bundle, beliefs, obs_history, t_now, opts)
      end,
      provenance_of(bundle)
    )
  end

  defp do_choose_action(bundle, beliefs, obs_history, t_now, opts) do
    # Fold sensory (γ_A) and transition (γ_B) precision into A and B once,
    # here, so every downstream step — fresh_beliefs, the VMP sweep, F and
    # G — sees a single consistent precision-weighted generative model.
    bundle = apply_precision(bundle)
    %{a: a, b: b_per_action, c: c, d: d, e: e, policies: policies} = bundle
    validate_preferences!(a, c, e, policies)

    # Learned-likelihood inference: when A is being learned, the state-update
    # and VFE accuracy terms use ln E[A] built from the counts.
    # `nil` ⇒ fixed likelihood, callers log `a`. Computed from the post-precision
    # bundle; precision weighting touches only `:a`/`:b`, never the counts.
    ln_a = inference_log_a(bundle)

    c_log =
      case c do
        [h | _] = list when is_list(h) -> list
        vec when is_list(vec) -> vec
      end

    # Receding-horizon. `bundle.d` is set by the caller (Plan /
    # SophisticatedPlan) to the agent's previous-step marginal, so the
    # sweep's τ=0 prior is anchored at the agent's current belief —
    # not the original point-mass-at-start D. On step 0 the incoming
    # beliefs map is empty; fresh_beliefs rolls the (updated) D
    # forward. On subsequent steps we reuse the previous chain so the
    # per-policy rollouts retain their history-informed future
    # predictions.
    # A cold start (no chains yet) gets the full shared cap; a warm start continues
    # a descent Perceive already ran (monotone under Gauss-Seidel), so a short
    # continuation budget keeps the per-tick cost where it was (issue #146).
    cold? = map_size(beliefs) == 0

    beliefs =
      if cold?,
        do: fresh_beliefs(bundle),
        else: beliefs

    # Issue #146: cold starts use the SAME cap as Perceive (inference_max_iters/0);
    # warm starts get a 3-pass continuation. Either way :tol ends it after one pass
    # when Perceive already converged. A caller holding Perceive's converged stamp for
    # this exact model (`warm: {:scored_as_is, stamp}`) skips the continuation, so Plan
    # scores the very belief Perceive produced.
    {beliefs, sweep} =
      case Keyword.get(opts, :warm, :resweep) do
        {:scored_as_is, %{converged?: true}} when not cold? ->
          {beliefs, %{mode: :scored_as_is, passes: 0, converged?: true}}

        _ ->
          {swept, stats} =
            sweep_state_beliefs_with_stats(
              beliefs,
              policies,
              b_per_action,
              a,
              obs_history,
              d,
              if(cold?, do: @inference_max_iters, else: 3),
              ln_a: ln_a,
              precision_vector: Map.get(bundle, :precision_vector),
              provenance: provenance_of(bundle),
              inference_path: Map.get(bundle, :inference_path, inference_path()),
              tol: @inference_tol
            )

          {swept, %{mode: :resweep, passes: stats.passes, converged?: stats.converged?}}
      end

    # Receding-horizon: chain[0] is "now" (swept with the latest obs),
    # chain[1..H] are pure predictions. EFE therefore scores everything
    # past τ=0 as "future" — we pass `t_now_eff = 0` to the
    # expected-free-energy loop so its `tau <= t_now` guard drops only
    # the current state and includes every rollout step.
    t_now_eff = 0

    # Policy-independent quantities, computed once (issue #141).
    ll0 =
      case List.last(obs_history) do
        nil -> nil
        o -> likelihood_message(a, ln_a, o, Map.get(bundle, :precision_vector))
      end

    provenance = provenance_of(bundle)

    # Issue #235: a LEARNED A uses the Dirichlet-expected entropy E[H(A)], which accounts
    # for uncertainty about A (the sweep and VFE plug in E[A]); a fixed A keeps H(A).
    # Deliberately not H(E[A]), although that would match the plug-in inference: in a
    # review's forked_paths learning episodes, H(E[A]) never reached the goal (the agent
    # oscillated) and E[H(A)] did. `SophisticatedPlan` uses the same choice. There is no
    # fallback for gamma_a != 1: a Dirichlet has no precision-weighted counterpart, so
    # E[H(A)] is always taken over the raw counts, while the sweep and the VFE
    # (`inference_log_a/1`) and the risk (`apply_precision/1`) use gamma_a-weighted
    # likelihoods. With learning and gamma_a != 1 the ambiguity therefore ignores gamma_a.
    ambiguity_h =
      case Map.get(bundle, :dirichlet_a_counts) do
        counts when ln_a != nil and counts != nil -> M.dirichlet_expected_entropy(counts)
        _ -> M.ambiguity_vector(a)
      end

    path = Map.get(bundle, :inference_path, inference_path())

    b_rows =
      if path == :marginal_message_passing,
        do: Map.new(b_per_action, fn {k, m} -> {k, sparse_rows(m)} end),
        else: nil

    sparse_log_b =
      if path == :marginal_message_passing,
        do: nil,
        else: Map.new(b_per_action, fn {k, m} -> {k, sparse_log(m)} end)

    f_vec =
      policies
      |> Enum.with_index()
      |> Enum.map(fn {policy, pi} ->
        variational_free_energy(
          Map.fetch!(beliefs, pi),
          policy,
          b_per_action,
          a,
          obs_history,
          d,
          ln_a: ln_a,
          ll0: ll0,
          provenance: provenance,
          inference_path: path,
          b_rows: b_rows,
          sparse_log_b: sparse_log_b,
          precision_vector: Map.get(bundle, :precision_vector)
        )
      end)

    # Issue #50: F_exact, report-only (never enters the policy posterior below).
    ll0_exact =
      case List.last(obs_history) do
        nil -> nil
        o -> likelihood_message_exact(a, ln_a, o, Map.get(bundle, :precision_vector))
      end

    f_exact_vec =
      policies
      |> Enum.with_index()
      |> Enum.map(fn {policy, pi} ->
        variational_free_energy_exact(
          Map.fetch!(beliefs, pi),
          policy,
          b_per_action,
          a,
          obs_history,
          d,
          ln_a: ln_a,
          ll0_exact: ll0_exact,
          provenance: provenance,
          inference_path: path,
          b_rows: b_rows,
          precision_vector: Map.get(bundle, :precision_vector)
        )
      end)

    # Capstone ablation 2 — `:efe_ambiguity` (default true) lets a bundle drop
    # the EFE information/ambiguity term to show the epistemic drive matters.
    efe_ambiguity = Map.get(bundle, :efe_ambiguity, true)

    terms = shared_efe_terms(beliefs, a, ambiguity_h, c_log, t_now_eff, efe_ambiguity)

    # Optional `:lookahead` (default 0, the textbook G): the EFE still to come after the
    # plan's last step, see `cost_to_go/5`.
    to_go =
      case Map.get(bundle, :lookahead, 0) do
        0 ->
          nil

        n ->
          a
          |> cost_to_go(b_per_action, c_log, n, ambiguity: efe_ambiguity)
          |> List.last()
      end

    efe_per_policy =
      policies
      |> Enum.with_index()
      |> Enum.map(fn {_policy, pi} ->
        expected_free_energy(Map.fetch!(beliefs, pi), a, c_log, t_now_eff,
          ambiguity: efe_ambiguity,
          provenance: provenance,
          ambiguity_h: ambiguity_h,
          terms: terms
        )
        |> beyond_plan(to_go, beliefs[pi])
      end)

    g_vec = Enum.map(efe_per_policy, & &1.total)

    # Softmax temperature defaults to 2.0 so the policy posterior isn't
    # dominated by micro-differences in F/G when no horizon-H policy can
    # reach the goal. Deterministic callers can pin `:softmax_temperature`
    # to 1.0 on their bundle to recover the textbook σ(ln E − F − G) form.
    temperature = Map.get(bundle, :softmax_temperature, 2.0)
    # Policy precision γ on G (curriculum spec). Defaults to 1.0 — identity —
    # so existing bundles are unchanged; the Week-10 lab sweeps :gamma_g.
    gamma_g = Map.get(bundle, :gamma_g, 1.0)

    pi_post =
      policy_posterior(f_vec, g_vec, e,
        gamma: gamma_g,
        temperature: temperature,
        provenance: provenance
      )

    # Receding-horizon controller: **always take the first action of the
    # selected policy**. Re-planning happens every step, so indexing into
    # `policies[t_now+1]` (the old behaviour) was wrong — when t_now ≥
    # horizon it fell off the end and repeated a single action forever.
    #
    # Selection mode is `:sample` by default — sample from π — because on
    # adversarial mazes (Deceptive Dead End, …) every horizon-H policy has
    # near-identical EFE, and pure `:argmax` picks the first-enumerated
    # policy deterministically, producing infinite wall-bumps. Callers
    # that need a deterministic agent can opt back into argmax via the
    # bundle's `:action_selection` field.
    selection_mode = Map.get(bundle, :action_selection, :sample)

    best_idx =
      case selection_mode do
        :argmax ->
          {_best_prob, idx} =
            pi_post
            |> Enum.with_index()
            |> Enum.max_by(fn {p, _} -> p end)

          idx

        _ ->
          # Issue #6 / #148: `cmd/2` must be pure. The draw is a pure function
          # of a bundle seed (`:rng_seed`, default 0) and the call's own inputs
          # (history length, t, the policy posterior), so identical input gives
          # identical output while distinct ticks / seeds still explore.
          seed =
            :erlang.phash2(
              {Map.get(bundle, :rng_seed, 0), length(obs_history), t_now,
               Enum.map(pi_post, &Float.round(&1, 9))},
              4_294_967_296
            )

          sample_index(pi_post, seed)
      end

    best_policy = Enum.at(policies, best_idx)

    # Build gate #6 — the action is read off the *marginal* action posterior
    # Q(uₜ) = Σ_{π : πₜ = u} Q(π), never raw G. `:argmax` takes argmax_u Q(uₜ)
    # (deterministic tie-break in the bundle's canonical action order); `:sample`
    # takes the first action of a policy sampled from Q(π), which is exactly a
    # draw from Q(uₜ). For goal-directed tasks argmax_u Q(uₜ) coincides with the
    # MAP policy's first action, but the marginal is the canonical readout.
    action_marginal = action_marginal(policies, pi_post)

    action =
      case selection_mode do
        :argmax ->
          ordered_actions(bundle, policies)
          |> Enum.max_by(fn u -> Map.get(action_marginal, u, 0.0) end)

        _ ->
          List.first(best_policy)
      end

    # Phase L — the best-policy's belief chain is already available in
    # `beliefs[best_idx]`; surface it so Plan/Episode can forward it
    # to the UI for the trajectory overlay.
    best_chain = Map.get(beliefs, best_idx, [])

    %{
      action: action,
      policy_posterior: pi_post,
      f: f_vec,
      f_exact: f_exact_vec,
      g: g_vec,
      efe_per_policy: efe_per_policy,
      beliefs: beliefs,
      # chain[0] IS "now" under receding-horizon semantics — the
      # heatmap reads belief at τ=0 (current position estimate), not
      # the rollout endpoint.
      marginal_state_belief: marginal_over_policies_p(beliefs, pi_post, 0, provenance),
      best_policy_chain: best_chain,
      # Marginal action posterior Q(uₜ) — the gate-6 readout the action came from.
      action_marginal: action_marginal,
      telemetry: %{
        policies: policies,
        sweep: sweep,
        best_policy_index: best_idx,
        selected_action: action,
        best_policy_chain: best_chain
      }
    }
  end

  defp beyond_plan(efe, nil, _chain), do: efe

  defp beyond_plan(efe, to_go, chain) do
    rest = M.dot(List.last(chain), to_go)
    efe |> Map.put(:beyond_plan, rest) |> Map.update!(:total, &(&1 + rest))
  end

  # Issue #28 §3: an empty C made the risk term 0 and a short E made a posterior with
  # fewer entries than policies (ArithmeticError deep inside); fail early and typed.
  # (C is log-preferences; builders normalise it so exp(C) sums to 1 — callers
  # supplying raw logits shift G by logsumexp(C) and should normalise.)
  defp validate_preferences!(a, c, e, policies) do
    n_obs = length(a)

    c_ok =
      case c do
        [[_ | _] | _] = per_tau -> Enum.all?(per_tau, &(length(&1) == n_obs))
        [_ | _] = vec -> length(vec) == n_obs
        _ -> false
      end

    unless c_ok do
      raise ArgumentError,
            "choose_action: preference vector C must be non-empty with one entry per observation (#{n_obs})"
    end

    if is_list(e) and length(e) != length(policies) do
      raise ArgumentError,
            "choose_action: habit prior E has #{length(e)} entries for #{length(policies)} policies"
    end

    :ok
  end

  # Q(uₜ) = Σ_{π : πₜ = u} Q(π) — marginalise the policy posterior onto the
  # immediate action. Keys are the first-action atoms; values sum to 1.
  defp action_marginal(policies, pi_post) do
    policies
    |> Enum.zip(pi_post)
    |> Enum.reduce(%{}, fn {policy, p}, acc ->
      Map.update(acc, List.first(policy), p, &(&1 + p))
    end)
  end

  # Canonical action order for deterministic argmax tie-breaking: the bundle's
  # declared `:actions`, falling back to first-appearance order in the policies.
  defp ordered_actions(bundle, policies) do
    case Map.get(bundle, :actions) do
      [_ | _] = actions -> actions
      _ -> policies |> Enum.map(&List.first/1) |> Enum.uniq()
    end
  end

  @doc "Marginalise state beliefs over the policy posterior at a given time-step."
  @spec marginal_over_policies(%{non_neg_integer() => belief()}, M.vec(), integer()) :: M.vec()
  def marginal_over_policies(beliefs, pi_post, t_now),
    do: marginal_over_policies_p(beliefs, pi_post, t_now, nil)

  defp marginal_over_policies_p(beliefs, pi_post, t_now, provenance) do
    with_span(
      :marginal_over_policies,
      3,
      fn -> do_marginal_over_policies(beliefs, pi_post, t_now) end,
      provenance
    )
  end

  defp do_marginal_over_policies(beliefs, pi_post, t_now) do
    # Receding-horizon guard — each policy's belief chain is length
    # (policy_depth + 1); after the agent has taken more steps than
    # that, `t_now` would index past the chain and fall back to
    # chain[0] (the rollout's origin = D = point mass at start),
    # which makes the belief heatmap snap back to "I'm at start"
    # even though the agent has moved on. Cap tau at the last
    # valid chain index so we always render the planner's terminal
    # predicted marginal instead.
    first_chain = beliefs |> Map.values() |> List.first()
    chain_len = if is_list(first_chain), do: length(first_chain), else: 0
    tau = max(t_now, 0) |> min(max(chain_len - 1, 0))

    beliefs
    |> Enum.sort_by(fn {pi, _} -> pi end)
    |> Enum.reduce(nil, fn {pi, chain}, acc ->
      s = Enum.at(chain, tau) || List.first(chain)
      p = Enum.at(pi_post, pi)
      scaled = M.scale(s, p)

      if is_nil(acc), do: scaled, else: M.add(acc, scaled)
    end)
    |> M.normalise()
  end

  # ---------------------------------------------------------------------------
  # Initialisers
  # ---------------------------------------------------------------------------

  @doc """
  Build a fresh `%{policy_index => belief()}` by rolling D forward under each
  policy's B^π. This is the clean prior predictive, which is also the correct
  starting point for a VMP sweep — the alternative (uniform or D-at-every-τ)
  causes the future-message term in eq. 4.13 to pull beliefs toward τ=0.
  """
  @spec fresh_beliefs(map()) :: %{non_neg_integer() => belief()}
  def fresh_beliefs(bundle) do
    with_span(:fresh_beliefs, 1, fn -> do_fresh_beliefs(bundle) end, provenance_of(bundle))
  end

  defp do_fresh_beliefs(bundle) do
    %{d: d, horizon: h, b: b_per_action, policies: policies} = bundle

    prov = provenance_of(bundle)
    b_rows = Map.new(b_per_action, fn {k, m} -> {k, sparse_rows(m)} end)

    policies
    |> Enum.with_index()
    |> Enum.into(%{}, fn {policy, pi} ->
      {pi, rollout_span(d, policy, b_rows, h, prov)}
    end)
  end

  @doc "Pure forward predictive rollout: s^π_0 = D, s^π_{τ+1} = B^π_τ s^π_τ."
  @spec rollout_forward(M.vec(), [atom()], map(), non_neg_integer()) :: belief()
  def rollout_forward(d, policy, b_per_action, horizon) do
    b_rows = Map.new(Map.take(b_per_action, policy), fn {k, m} -> {k, sparse_rows(m)} end)
    rollout_span(d, policy, b_rows, horizon, nil)
  end

  defp rollout_span(d, policy, b_rows, horizon, provenance) do
    with_span(
      :rollout_forward,
      4,
      fn -> do_rollout_forward(d, policy, b_rows, horizon) end,
      provenance
    )
  end

  # Issue #5: ONE rule for every place that indexes a policy by time step.
  # A policy shorter than the horizon (policy_depth < horizon) repeats its LAST
  # action; a longer one simply has unused tail actions. The sweep, the VFE and
  # the rollout must agree, otherwise the chain is built with one model and
  # scored with another (or raises KeyError on a nil action).
  defp policy_action(policy, tau), do: Enum.at(policy, min(tau, length(policy) - 1))

  defp do_rollout_forward(d, policy, b_rows, horizon) do
    # `//1`: horizon = 0 is an empty step range, not the descending [0, -1].
    Enum.reduce(0..(horizon - 1)//1, [d], fn tau, acc ->
      latest = hd(acc)
      action = policy_action(policy, tau)
      [rows_mv(Map.fetch!(b_rows, action), latest) | acc]
    end)
    |> Enum.reverse()
  end

  # ---------------------------------------------------------------------------
  # Telemetry helper — wraps every public call in a uniform span.
  # Plan §8.4. The caller's context (agent_id, spec_id, …) is picked up by
  # the AgentPlane.Telemetry.Bus forwarder via Process.get/1, so no
  # equation registry or agent-plane concerns leak into this pure module.
  # ---------------------------------------------------------------------------
  # Issue #29 item 11: provenance belongs to the CALL. The bundle-derived keys ride in the
  # span metadata (the Bus prefers them over the ambient process-dictionary context, which
  # is wrong when one agent's context is active while another's bundle is evaluated).
  defp provenance_of(bundle) when is_map(bundle) do
    case Map.take(bundle, [:bundle_id, :spec_id, :family_id, :verification_status]) do
      empty when map_size(empty) == 0 -> nil
      prov -> prov
    end
  end

  defp provenance_of(_), do: nil

  defp with_span(fn_name, arity, body_fn, provenance \\ nil) do
    meta =
      if provenance,
        do: %{fn: fn_name, arity: arity, provenance: provenance},
        else: %{fn: fn_name, arity: arity}

    # While the body of a bundle-bearing call runs, its provenance is published
    # in the process dict so the inner spans (sweep, EFE, ... -- which take no
    # bundle) inherit the CALL's model identity rather than an unrelated ambient
    # agent context (issue #29 item 11).
    previous = Process.get(:wm_dt_provenance)
    if provenance, do: Process.put(:wm_dt_provenance, provenance)

    try do
      :telemetry.span(@telemetry_event, meta, fn ->
        result = body_fn.()
        {result, meta}
      end)
    after
      if provenance do
        if previous,
          do: Process.put(:wm_dt_provenance, previous),
          else: Process.delete(:wm_dt_provenance)
      end
    end
  end

  # Draw one index according to the categorical distribution `p`, using a pure
  # (explicitly seeded) RNG state rather than the process-global one.
  # Expects `p` to be non-negative and approximately normalised; we do
  # not re-normalise here (the caller hands us softmaxed output).
  defp sample_index(p, seed) when is_list(p) do
    {u, _} = :rand.uniform_s(:rand.seed_s(:exsss, seed))

    {idx, _} =
      p
      |> Enum.with_index()
      |> Enum.reduce_while({0, 0.0}, fn {pi, i}, {_, acc} ->
        acc = acc + pi
        if u <= acc, do: {:halt, {i, acc}}, else: {:cont, {i, acc}}
      end)

    idx
  end
end
