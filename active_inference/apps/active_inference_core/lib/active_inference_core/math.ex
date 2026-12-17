defmodule ActiveInferenceCore.Math do
  @moduledoc """
  Low-level numerical primitives used by the discrete-time Active Inference core.

  All operations are on plain Elixir lists (vectors) and lists-of-lists (matrices).
  We deliberately avoid a binding to Nx / external tensor libraries so the
  workbench compiles on a bare Elixir/OTP install — the maze MVP fits easily
  in pure BEAM math.
  """

  @typedoc "A probability vector (1-D)."
  @type vec :: [float()]

  @typedoc "A matrix as a list of row vectors."
  @type mat :: [vec()]

  @eps 1.0e-16

  # ---------------------------------------------------------------------------
  # Vector / matrix utilities
  # ---------------------------------------------------------------------------

  @doc """
  Element-wise natural log with `@eps` floor to prevent −∞.

  Probabilities may not be negative: an entry below `-1.0e-9` raises
  `ArgumentError` (a negative value used to be silently floored, hiding a bug;
  round-off noise within the tolerance is still floored).

  Note (issue #28 §7): flooring `ln 0` at `ln 1e-16` makes the expected-log
  transition message `(ln B) s` of a near-deterministic B very strong, so the
  mean-field sweep (`inference_path: :mean_field_vmp`) can saturate a posterior (it is
  not exact Bayes). The default `:marginal_message_passing` path avoids the echo (see
  `ActiveInferenceCore.DiscreteTime.inference_path/0`).
  """
  @spec log_eps(vec()) :: vec()
  def log_eps(v) when is_list(v) do
    Enum.map(v, fn x ->
      if x < -1.0e-9, do: raise(ArgumentError, "log_eps: negative probability #{x}")
      :math.log(max(x, @eps))
    end)
  end

  @doc "Element-wise natural log of a matrix."
  @spec log_eps_mat(mat()) :: mat()
  def log_eps_mat(m), do: Enum.map(m, &log_eps/1)

  # The smallest positive double. ln of it, -744.44, is the finite stand-in for ln 0.
  @tiny 5.0e-324

  @doc """
  Element-wise natural log that is exact for every positive double (issue #50).

  Unlike `log_eps/1` (floor 1e-16, used for the inference messages), only an exact
  zero is floored: ln 0 is reported as ln(5.0e-324) = -744.44, the finite stand-in for
  -infinity (BEAM floats have none). Used where a score or a bound is reported, such as
  `ActiveInferenceCore.DiscreteTime.variational_free_energy_exact/7` and the habit prior.
  Same guard against negative entries as `log_eps/1`.
  """
  @spec log_exact(vec()) :: vec()
  def log_exact(v) when is_list(v) do
    Enum.map(v, fn x ->
      if x < -1.0e-9, do: raise(ArgumentError, "log_exact: negative probability #{x}")
      :math.log(max(x, @tiny))
    end)
  end

  @doc "Element-wise `log_exact/1` of a matrix."
  @spec log_exact_mat(mat()) :: mat()
  def log_exact_mat(m), do: Enum.map(m, &log_exact/1)

  @doc "Element-wise product of two equal-length vectors."
  @spec hadamard(vec(), vec()) :: vec()
  def hadamard(a, b) do
    same_length!(a, b, "hadamard")
    Enum.zip_with(a, b, &(&1 * &2))
  end

  @doc "Dot product of two vectors."
  @spec dot(vec(), vec()) :: float()
  def dot(a, b) do
    # One pass, no intermediate list: this is the planner's innermost loop. A
    # length mismatch leaves a non-empty tail on one side and raises below.
    dot(a, b, 0, a, b)
  end

  defp dot([x | xs], [y | ys], acc, a, b), do: dot(xs, ys, acc + x * y, a, b)
  defp dot([], [], acc, _a, _b), do: acc
  defp dot(_, _, _, a, b), do: same_length!(a, b, "dot")

  # Issue #149: zipping silently truncates to the shorter vector, which turned a
  # shape bug into a plausible (even negative-KL) number. Fail loudly instead.
  defp same_length!(a, b, fun) do
    if length(a) != length(b) do
      raise ArgumentError,
            "#{fun}: vectors must have equal length (got #{length(a)} and #{length(b)})"
    end

    :ok
  end

  @doc "Sum of a vector."
  @spec sum(vec()) :: float()
  def sum(v), do: Enum.sum(v)

  @doc "Vector scaling."
  @spec scale(vec(), number()) :: vec()
  def scale(v, k), do: Enum.map(v, &(&1 * k))

  @doc "Vector addition."
  @spec add(vec(), vec()) :: vec()
  def add(a, b), do: Enum.zip_with(a, b, &(&1 + &2))

  @doc "Vector subtraction."
  @spec sub(vec(), vec()) :: vec()
  def sub(a, b), do: Enum.zip_with(a, b, &(&1 - &2))

  @doc "Outer product `u ⊗ v`: matrix `M[i][j] = u_i · v_j`."
  @spec outer(vec(), vec()) :: mat()
  def outer(u, v), do: Enum.map(u, fn ui -> Enum.map(v, &(ui * &1)) end)

  @doc "Matrix transpose."
  @spec transpose(mat()) :: mat()
  def transpose([]), do: []
  def transpose([[] | _]), do: []

  def transpose(m) do
    m
    |> Enum.zip()
    |> Enum.map(&Tuple.to_list/1)
  end

  @doc "Matrix-vector product: M (n×m) × v (m) -> (n)."
  @spec matvec(mat(), vec()) :: vec()
  def matvec(m, v), do: Enum.map(m, fn row -> dot(row, v) end)

  @doc "Element-wise log of a matrix times a vector: ln(M) · v."
  @spec log_matvec(mat(), vec()) :: vec()
  def log_matvec(m, v), do: matvec(log_eps_mat(m), v)

  # ---------------------------------------------------------------------------
  # Probability-simplex utilities
  # ---------------------------------------------------------------------------

  @doc "Normalise a vector so its entries sum to 1. Empty vector returns itself."
  @spec normalise(vec()) :: vec()
  def normalise([]), do: []

  def normalise(v) do
    # Scale by the max first so neither `sum` nor `1/sum` can overflow or
    # underflow (subnormal / ~1e308 inputs; issue #50).
    mx = Enum.max(v)

    if mx <= 0.0 do
      Enum.map(v, fn _ -> 1.0 / length(v) end)
    else
      scaled = Enum.map(v, &(&1 / mx))
      scale(scaled, 1.0 / sum(scaled))
    end
  end

  @doc """
  Softmax: σ(v)_i = exp(v_i) / Σ_j exp(v_j). Uses the standard max-shift trick.
  """
  @spec softmax(vec()) :: vec()
  def softmax([]), do: []

  def softmax(v) do
    m = Enum.max(v)
    # Compare before subtracting: `x - m` can itself overflow for finite opposite-sign
    # extremes (issue #28 §8); anything >700 below the max contributes exactly 0.
    ex = Enum.map(v, fn x -> if x < m - 700.0, do: 0.0, else: :math.exp(x - m) end)
    z = Enum.sum(ex)
    Enum.map(ex, &(&1 / z))
  end

  @doc "Shannon entropy H[p] = −Σ p_i ln p_i."
  @spec entropy(vec()) :: float()
  def entropy(p), do: -dot(p, log_eps(p))

  @doc "KL divergence D_KL[q || p]."
  @spec kl(vec(), vec()) :: float()
  def kl(q, p), do: dot(q, sub(log_eps(q), log_eps(p)))

  @doc """
  Exact KL[q ‖ p]: `:infinity` when `q` puts mass where `p` has none, otherwise
  the analytic value (terms with `q_i = 0` contribute 0).

  `kl/2` floors both sides at `1.0e-16`, so disjoint support reads as ≈ 36.8
  instead of +∞ (BEAM floats cannot hold ∞). Use this when the distinction
  matters (issue #50).
  """
  @spec kl_checked(vec(), vec()) :: float() | :infinity
  def kl_checked(q, p) do
    same_length!(q, p, "kl_checked")

    if Enum.zip(q, p) |> Enum.any?(fn {qi, pi} -> qi > 0.0 and pi <= 0.0 end) do
      :infinity
    else
      Enum.zip(q, p)
      |> Enum.reduce(0.0, fn
        {qi, _}, acc when qi <= 0.0 -> acc
        {qi, pi}, acc -> acc + qi * :math.log(qi / pi)
      end)
    end
  end

  @doc """
  Per-state ambiguity vector used in expected free energy:

      H ≜ −diag(A · ln A)         (eq. 4.10 / B.29)

  Returns a vector of length equal to the number of columns (states) of A.
  """
  @spec ambiguity_vector(mat()) :: vec()
  def ambiguity_vector(a) do
    # for each column j: -sum_i A_{ij} ln A_{ij}
    cols = transpose(a)

    Enum.map(cols, fn col ->
      -dot(col, log_eps(col))
    end)
  end

  @doc """
  Precision-weight a column-stochastic matrix.

  Each column is treated as a categorical distribution and re-sharpened by
  the precision exponent `gamma`:

      M_γ[i][j] = M[i][j]^γ / Σ_k M[k][j]^γ

  `gamma == 1.0` returns the matrix unchanged. `gamma > 1` sharpens — the
  distribution concentrates (higher precision); `0 < gamma < 1` flattens it
  toward uniform (lower precision).

  A deterministic column (a point mass such as `[1.0, 0.0]`) is invariant
  under any `gamma > 0`, because `0.0^γ = 0.0` — the power transform cannot
  spread a point mass. Precision weighting is only expressive on columns
  that are already stochastic.
  """
  @spec precision_weight(mat(), number()) :: mat()
  def precision_weight(m, gamma) when gamma == 1.0, do: m

  def precision_weight(m, gamma) do
    g = max(gamma, @eps)

    # Log-space with a max shift: x^g / Σ x^g == softmax(g·ln x). Cannot
    # overflow for large gamma or underflow the whole column for small x
    # (issue #50). Exact zeros stay zero.
    m
    |> transpose()
    |> Enum.map(fn col ->
      logs = Enum.map(col, fn x -> if x > 0.0, do: g * :math.log(x), else: nil end)

      case Enum.reject(logs, &is_nil/1) do
        [] ->
          col

        present ->
          mx = Enum.max(present)
          powered = Enum.map(logs, fn l -> if l, do: :math.exp(l - mx), else: 0.0 end)
          scale(powered, 1.0 / sum(powered))
      end
    end)
    |> transpose()
  end

  # ---------------------------------------------------------------------------
  # Dirichlet / Bayesian model learning (expected sufficient statistics)
  # ---------------------------------------------------------------------------

  @doc """
  Digamma function ψ(x) = d/dx ln Γ(x), for x > 0.

  Uses the recurrence ψ(x) = ψ(x+1) − 1/x to push the argument to x ≥ 6, then
  the asymptotic expansion

      ψ(x) ≈ ln x − 1/(2x) − 1/(12x²) + 1/(120x⁴) − 1/(252x⁶) + 1/(240x⁸) − 1/(132x¹⁰)

  Accurate to better than 1e-10 over the whole positive axis. ψ(1) = −γ ≈
  −0.5772156649 (the Euler–Mascheroni constant); ψ(x+1) = ψ(x) + 1/x.
  """
  @spec digamma(number()) :: float()
  def digamma(x) when is_number(x) and x > 0, do: digamma_shift(x * 1.0, 0.0)

  defp digamma_shift(x, acc) when x < 6.0, do: digamma_shift(x + 1.0, acc - 1.0 / x)

  defp digamma_shift(x, acc) do
    f = 1.0 / (x * x)

    acc + :math.log(x) - 0.5 / x +
      f *
        (-1.0 / 12.0 +
           f * (1.0 / 120.0 + f * (-1.0 / 252.0 + f * (1.0 / 240.0 + f * (-1.0 / 132.0)))))
  end

  @doc """
  Expected log of a Dirichlet-parameterised likelihood matrix.

  Given a matrix of Dirichlet concentration counts `α` whose **columns** index
  the categorical being learned (here `A_ij = P(o=i | s=j)`, so column `j` is a
  categorical over outcomes with counts `α_·j`), returns the matrix of expected
  logs under the Dirichlet posterior:

      E[ln A_ij] = ψ(α_ij) − ψ(Σ_k α_kj)

  This is the exact variational expectation (eq 7.10), the form to use for model
  or structure comparison. State inference here plugs in `ln E[A_ij]` instead, see
  `ActiveInferenceCore.DiscreteTime.inference_log_a/1`. By Jensen's
  inequality E[ln A] ≤ ln E[A], so these values sit at or below the log-mean
  whenever a column carries finite evidence. Counts are floored at `@eps` so a
  zero count cannot send ψ to −∞.
  """
  @spec dirichlet_expected_log(mat()) :: mat()
  def dirichlet_expected_log(alpha) do
    alpha
    |> transpose()
    |> Enum.map(fn col ->
      col = Enum.map(col, &max(&1, @eps))
      psi_sum = digamma(sum(col))
      Enum.map(col, fn a -> digamma(a) - psi_sum end)
    end)
    |> transpose()
  end

  @doc """
  Expected entropy of each column of a Dirichlet-count matrix (issue #235):

      E[H(A_·j)] = ψ(α_0j + 1) − Σ_i (α_ij / α_0j) · ψ(α_ij + 1),   α_0j = Σ_i α_ij

  This is the ambiguity a learned likelihood really has — NOT the entropy of the mean
  `H(E[A])`, which Jensen overestimates (by ~2 nats on a fresh low-count column).
  Returns a vector over columns (hidden states).
  """
  @spec dirichlet_expected_entropy(mat()) :: vec()
  def dirichlet_expected_entropy(alpha) do
    alpha
    |> transpose()
    |> Enum.map(fn col ->
      col = Enum.map(col, &max(&1, @eps))
      a0 = sum(col)
      digamma(a0 + 1.0) - Enum.sum(Enum.map(col, fn a -> a / a0 * digamma(a + 1.0) end))
    end)
  end

  # ---------------------------------------------------------------------------
  # Convenience: build categorical distributions
  # ---------------------------------------------------------------------------

  @doc "One-hot vector of dimension `n` with a 1 at 0-based index `i`."
  @spec one_hot(non_neg_integer(), non_neg_integer()) :: vec()
  def one_hot(n, _i) when n <= 0, do: []

  def one_hot(n, i) do
    for k <- 0..(n - 1), do: if(k == i, do: 1.0, else: 0.0)
  end

  @doc "Uniform probability vector of dimension `n`."
  @spec uniform(non_neg_integer()) :: vec()
  def uniform(n) when n <= 0, do: []
  def uniform(n), do: List.duplicate(1.0 / n, n)
end
