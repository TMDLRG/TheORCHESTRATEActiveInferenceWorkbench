defmodule AgentPlane.ExactInference do
  @moduledoc """
  Brute-force exact Bayesian inference over a finite-state HMM.

  **This module exists exclusively to verify the variational inference
  identities used by the active-inference path** (`F[Q] ≥ -ln p(y)`,
  `ELBO ≤ ln p(y)`, etc.). It is **not** part of the production
  inference loop and is *deliberately named distinctly* from the
  variational path so the two cannot be confused — see the audit
  adjudication anchor "q is recognition density vs p(η|y) is exact
  posterior under the generative model — separate code paths".

  All functions operate on **bundles** (the same shape produced by
  `AgentPlane.BundleBuilder.*`). They never accept an agent struct as
  input — the exact posterior is a property of the (generative model,
  observation sequence) pair, not of any specific recognition density.

  ## Scope (intentional)

  - Only single-policy / open-loop sequences. No EFE planning here.
  - Only flat (un-factorised) bundles. The factor structure of larger
    bundles makes brute-force enumeration infeasible (n_states grows
    multiplicatively); the bound tests use a 2-state Simple meadow
    where brute force is trivial.
  - Discrete observations (one-hot vectors).

  These restrictions are *not* mathematical limitations of the
  identities being verified — they are practical limits on enumeration.
  The identities themselves hold for any well-formed POMDP.

  ## Identities verified by callers (`agent_plane/test/meadow/*`)

      For any recognition density q over hidden state sequences:

          F[q]   ≥  -ln p(y_{1:T})              (VFE upper-bounds surprisal)
          ELBO[q] ≤  ln p(y_{1:T})               (ELBO lower-bounds log evidence)
          F[q]   =  -ln p(y_{1:T}) + KL(q || p(x|y))   (the textbook decomposition)

  See:
    * Parr, Pezzulo, Friston (2022), eq. 2.5 (third line: divergence − evidence),
      3.2 and 4.2 (the bound on surprise), 4.11.
    * The audit's adjudication anchors (project `CLAUDE.md`).
  """

  alias ActiveInferenceCore.Math, as: M

  @typedoc "A flat HMM bundle — the subset of the Active Inference bundle this module needs."
  @type hmm_bundle :: %{
          required(:a) => M.mat(),
          required(:b) => %{atom() => M.mat()},
          required(:d) => M.vec()
        }

  @doc """
  Exact log-evidence `ln p(y_{1:T})` for an observation sequence under
  bundle's prior + transitions, marginalising over **all** hidden-state
  sequences via the standard forward algorithm.

      log p(y_{1:T}) = ln Σ_{x_{1:T}} p(y_{1:T}, x_{1:T})

  The forward algorithm runs in O(T · n_states²) time — feasible for
  the small bundles used in audit tests (n_states ∈ {2, 4, 8}).

  `obs_seq` is a list of one-hot observation vectors of length T (T ≥ 1).
  `actions` is a list of T-1 atoms (the actions taken between successive
  observations). When `actions == []`, the chain is "free dynamics" —
  every transition uses the action given as the `:default_action` opt, or
  the bundle's only action when its `:b` map has exactly one; with several
  actions and no `:default_action` it raises `ArgumentError`.
  """
  @spec log_evidence(hmm_bundle(), [M.vec()], [atom()], keyword()) :: float() | :neg_infinity
  def log_evidence(%{a: a, b: b, d: d} = bundle, obs_seq, actions, opts \\ [])
      when is_list(obs_seq) and is_list(actions) do
    actions = fill_free_dynamics(bundle, obs_seq, actions, opts)

    if length(obs_seq) - 1 != length(actions) do
      raise ArgumentError,
            "log_evidence: |obs_seq| - 1 must equal |actions| " <>
              "(got #{length(obs_seq)} obs, #{length(actions)} actions)"
    end

    [first_obs | rest_obs] = obs_seq

    # Scaled forward algorithm (issue #51). Each step's unnormalised alpha is
    # divided by its sum c_t and ln c_t is accumulated, so
    #     ln p(y_{1:T}) = Σ_t ln c_t
    # never underflows however long the sequence is. A step whose sum is 0
    # means the sequence is impossible under the model: `:neg_infinity`
    # (no finite floor that a long valid sequence could be confused with).
    alpha0 =
      d
      |> Enum.with_index()
      |> Enum.map(fn {dx, x} -> dx * obs_likelihood(a, x, first_obs) end)

    with {:ok, alpha, log_c0} <- scale_step(alpha0) do
      Enum.zip(rest_obs, actions)
      |> Enum.reduce_while({alpha, log_c0}, fn {y_t, action}, {alpha_prev, acc} ->
        b_a =
          Map.get(b, action) || raise "log_evidence: bundle.b missing action #{inspect(action)}"

        # alpha_t[x] = (Σ_x' alpha_{t-1}[x'] · B[a][x, x']) · P(y_t | x)
        alpha_t =
          for x <- 0..(length(alpha_prev) - 1) do
            transit =
              b_a
              |> Enum.at(x)
              |> Enum.zip(alpha_prev)
              |> Enum.reduce(0.0, fn {p, a_prev}, s -> s + p * a_prev end)

            transit * obs_likelihood(a, x, y_t)
          end

        case scale_step(alpha_t) do
          {:ok, scaled, log_c} -> {:cont, {scaled, acc + log_c}}
          :zero -> {:halt, :neg_infinity}
        end
      end)
      |> case do
        :neg_infinity -> :neg_infinity
        {_alpha, total} -> total
      end
    else
      :zero -> :neg_infinity
    end
  end

  # Normalise an alpha vector; returns the scaled vector and ln of its sum.
  # The max is factored out first so the sum itself cannot underflow/overflow.
  defp scale_step(alpha) do
    mx = Enum.max(alpha)

    if mx <= 0.0 do
      :zero
    else
      shifted = Enum.map(alpha, &(&1 / mx))
      s = Enum.sum(shifted)
      {:ok, Enum.map(shifted, &(&1 / s)), :math.log(mx) + :math.log(s)}
    end
  end

  @doc """
  Exact posterior `p(x_{1:T} | y_{1:T})` as a list of categorical
  distributions over hidden states (forward-backward).

  Returned: list of length T, each entry a length-n_states distribution.

  An observation sequence the model assigns zero probability has no posterior
  (`log_evidence/4` is `:neg_infinity`); it is reported as all-zero vectors, NOT a
  fabricated uniform distribution (issue #149).
  """
  @spec posterior_exact(hmm_bundle(), [M.vec()], [atom()], keyword()) :: [M.vec()]
  def posterior_exact(%{a: a, b: b, d: d} = bundle, obs_seq, actions, opts \\ []) do
    actions = fill_free_dynamics(bundle, obs_seq, actions, opts)

    if length(obs_seq) - 1 != length(actions) do
      raise ArgumentError,
            "posterior_exact: |obs_seq| - 1 must equal |actions|"
    end

    if log_evidence(bundle, obs_seq, actions, opts) == :neg_infinity do
      Enum.map(obs_seq, fn _ -> List.duplicate(0.0, length(d)) end)
    else
      do_posterior_exact(a, b, d, obs_seq, actions)
    end
  end

  defp do_posterior_exact(a, b, d, obs_seq, actions) do
    [first_obs | rest_obs] = obs_seq

    # Forward
    alpha0 =
      d
      |> Enum.with_index()
      |> Enum.map(fn {dx, x} -> dx * obs_likelihood(a, x, first_obs) end)
      |> M.normalise()

    # Per-step normalisation (issue #51): alpha/beta are only needed up to a
    # constant per time step because the posterior is normalised anyway.
    forwards =
      Enum.zip(rest_obs, actions)
      |> Enum.reduce([alpha0], fn {y_t, action}, acc ->
        prev = hd(acc)
        b_a = Map.fetch!(b, action)

        alpha =
          for x <- 0..(length(prev) - 1) do
            row = Enum.at(b_a, x)

            transit =
              Enum.zip(row, prev) |> Enum.reduce(0.0, fn {p, a_prev}, sum -> sum + p * a_prev end)

            transit * obs_likelihood(a, x, y_t)
          end
          |> M.normalise()

        [alpha | acc]
      end)
      |> Enum.reverse()

    # Backward
    n_states = length(d)
    last_beta = List.duplicate(1.0, n_states)

    backwards =
      Enum.zip(rest_obs, actions)
      |> Enum.reverse()
      |> Enum.reduce([last_beta], fn {y_t, action}, acc ->
        next_beta = hd(acc)
        b_a = Map.fetch!(b, action)

        # beta_{t}[x] = Σ_{x'} B[a][x', x] · P(y_{t+1} | x') · beta_{t+1}[x']
        beta_t =
          for x <- 0..(n_states - 1) do
            Enum.reduce(0..(n_states - 1), 0.0, fn xp, acc_xp ->
              p_trans = Enum.at(Enum.at(b_a, xp), x)
              p_em = obs_likelihood(a, xp, y_t)
              acc_xp + p_trans * p_em * Enum.at(next_beta, xp)
            end)
          end
          |> M.normalise()

        [beta_t | acc]
      end)

    # Combine and normalise per-time-step.
    Enum.zip(forwards, backwards)
    |> Enum.map(fn {alpha, beta} ->
      M.normalise(M.hadamard(alpha, beta))
    end)
  end

  @doc """
  Mean-field variational free energy of a fully-factorised
  recognition density `q(x_{0:T}) = ∏_t q_t(x_t)`, given the bundle
  and observation sequence.

  This is the **textbook** chain VFE used to verify the bound
  `F[q] ≥ -ln p(y)` (saturating at the joint exact posterior **only**
  when that posterior factorises, which is not generally the case for
  HMMs with non-deterministic dynamics — the mean-field bound is
  strict for most q).

  Distinct from `ActiveInferenceCore.DiscreteTime.variational_free_energy/7`
  only in scope: that one is the receding-horizon per-policy rollout (its τ = 0
  slot anchors to the latest observation, later slots carry no likelihood). Both
  use the SAME expected-log transition term `(ln B) q` (issue #28 §9: the docs
  used to claim `ln(B·q)` for the rollout), so the bound test verifies the
  canonical mean-field derivation the sweep descends.

      F[q] = Σ_t E_{q_t}[ ln q_t(x_t) ]
              - E_{q_0}[ ln p(y_0 | x_0) + ln p(x_0) ]
              - Σ_{t>0} E_{q_t}[ ln p(y_t | x_t) ]
              - Σ_{t>0} E_{q_t, q_{t-1}}[ ln p(x_t | x_{t-1}, a_{t-1}) ]

  The cross-term `E_{q_t, q_{t-1}}[ ln B_a[x_t, x_{t-1}] ]`
  factorises under mean-field as
  `q_t · (log_B_a · q_{t-1})` where `log_B_a` is the element-wise log
  of `B_a` (rows = x_t, cols = x_{t-1}).
  """
  @spec free_energy(hmm_bundle(), [M.vec()], [M.vec()], [atom()]) :: float() | :infinity
  def free_energy(%{a: a, b: b, d: d} = bundle, q_chain, obs_seq, actions) do
    if length(q_chain) != length(obs_seq) do
      raise ArgumentError, "free_energy: |q_chain| must equal |obs_seq|"
    end

    if length(actions) != length(q_chain) - 1 do
      raise ArgumentError, "free_energy: |actions| must equal |q_chain| - 1"
    end

    # An impossible observation sequence has ln p(y) = -inf, hence F >= -ln p(y) = +inf
    # for EVERY q; the log_eps floor would otherwise report a finite number (#149).
    if log_evidence(bundle, obs_seq, actions) == :neg_infinity do
      :infinity
    else
      chain_free_energy(a, b, d, q_chain, obs_seq, actions)
    end
  end

  defp chain_free_energy(a, b, d, q_chain, obs_seq, actions) do
    log_a_t = M.transpose(M.log_eps_mat(a))

    Enum.zip([q_chain, obs_seq, [nil | actions]])
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {{q_t, y_t, action}, t}, acc ->
      log_q = M.log_eps(q_t)
      log_likelihood = M.matvec(log_a_t, y_t)

      log_prior =
        if t == 0 do
          M.log_eps(d)
        else
          q_prev = Enum.at(q_chain, t - 1)
          b_a = Map.fetch!(b, action)
          # Mean-field cross-term: E_{q_{t-1}}[log B_a[x_t, x_{t-1}]]
          # = sum over x_{t-1} of q_prev[x_{t-1}] * log B_a[x_t, x_{t-1}]
          # = (log_B_a · q_prev)[x_t] — NOT log(B_a · q_prev), which is
          # a Jensen-tighter inequality that does not give the textbook
          # mean-field bound.
          M.matvec(M.log_eps_mat(b_a), q_prev)
        end

      contrib = M.dot(q_t, M.sub(log_q, M.add(log_likelihood, log_prior)))
      acc + contrib
    end)
  end

  @doc """
  ELBO of a recognition `q` chain. Convention: `ELBO = -F[q]`. Pure
  arithmetic identity — this function is just sugar around `free_energy/4`
  to keep the bound-test names readable.
  """
  @spec elbo(hmm_bundle(), [M.vec()], [M.vec()], [atom()]) :: float() | :neg_infinity
  def elbo(bundle, q_chain, obs_seq, actions) do
    case free_energy(bundle, q_chain, obs_seq, actions) do
      :infinity -> :neg_infinity
      f -> -f
    end
  end

  # -- Internal ---------------------------------------------------------------

  # Issue #28 §9: `actions == []` with more than one observation is the documented
  # "free dynamics" chain: every transition uses `opts[:default_action]`, or the
  # bundle's only action when it has exactly one.
  defp fill_free_dynamics(_bundle, obs_seq, [], _opts) when length(obs_seq) <= 1, do: []

  defp fill_free_dynamics(bundle, obs_seq, [], opts) do
    action =
      Keyword.get(opts, :default_action) ||
        case Map.keys(bundle.b) do
          [only] ->
            only

          _ ->
            raise ArgumentError,
                  "free dynamics needs :default_action (bundle has several actions)"
        end

    List.duplicate(action, length(obs_seq) - 1)
  end

  defp fill_free_dynamics(_bundle, _obs_seq, actions, _opts), do: actions

  # P(y_t | x_t = x) where y_t is a one-hot vector.
  defp obs_likelihood(a, x, y_t) do
    a
    |> Enum.with_index()
    |> Enum.reduce(0.0, fn {row, o}, acc ->
      acc + Enum.at(row, x) * Enum.at(y_t, o)
    end)
  end
end
