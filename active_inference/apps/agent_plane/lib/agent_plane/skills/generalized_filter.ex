defmodule AgentPlane.Skills.GeneralizedFilter do
  @moduledoc """
  Continuous-time generalized-coordinate filter.  G4 (RUNTIME_GAPS.md).

  One hidden state, one sensor, two orders of motion.  The beliefs are the
  position `x` and the velocity `v` (= x').  The data are the observation `y`
  and, when available, its rate `dy` (= y').

  ## Generative model and free energy (issue #58)

      p(y, y', x, x') = N(y; x, 1/pi_s) N(y'; x', 1/pi_s1) N(x'; f, 1/pi_f)

      F = 1/2 [pi_s (y - x)^2 + pi_s1 (y' - x')^2 + pi_f (x' - f)^2]

  `f` is the constant `:f_prior`.  The default 0 is a prior that the particle
  comes to rest: with no rate data `v` decays to 0.  The model is truncated at
  order 1: there is no x'' term and no f'(x) coupling (issue #28
  §5).  With no `dy` the middle term is absent.

  One call is an explicit Euler step on -dF, split into `n` equal sub-steps of
  `h = dt / n`:

      x <- x + h (v - kappa pi_s (x - y))
      v <- v - h kappa [pi_f (v - f) + pi_s1 (v - dy)]
      v <- v - h kappa pi_f (v - f)                          (no dy)

  For a constant `dy` the velocity settles at
  `(pi_s1 dy + pi_f f) / (pi_s1 + pi_f)`.  With no `dy` it decays toward `f`
  at the rate `kappa pi_f`.  `kappa` is the gradient-step gain.

  ## pi_s1, the precision of y'

  Units: precision of y' = [pi_s] * time^2.  An explicit `:pi_s1` wins.
  Otherwise it is `pi_s * dt^2 / 2` (0.0125 at the defaults): `dy` is taken to
  be the one-step difference `(y_k - y_(k-1)) / dt` of two samples with
  independent noise; its variance is `2 sigma^2 / dt^2`.  In generalized
  filtering the higher-order noise precisions shrink as the noise gets rougher
  (Friston 2008; Buckley, Kim, McGregor & Seth 2017).  `trajectory/2` and
  `AgentPlane.Actions.ContinuousStep` form `dy` that way; a caller who supplies
  `dy` without `pi_s1` gets the same default.  If the sensor noise is smooth
  across samples, pass `pi_s1: pi_s` ("assume smooth noise").  See
  `resolve_pi_s1/4`.

  ## Sub-steps

  `n = ceil(dt kappa max(pi_s, pi_f + pi_s1))` with `dy` and
  `ceil(dt kappa max(pi_s, pi_f))` without, so `1 - h kappa pi_s` and
  `1 - h kappa (pi_f + pi_s1)` lie in [0, 1): each coordinate relaxes without
  overshoot or sign flip.  A step that would need more than 10,000 sub-steps
  is refused with a `Jido.Error.ValidationError` (kind `:config`); see
  `substeps/5`.

  Scope is deliberately narrow (1 hidden state, 1 sensor, 2 orders) per
  the plan's G4 DONE criterion.
  """

  use Jido.Action,
    name: "generalized_filter_step",
    description: "One step of a continuous-time generalised-coordinate filter (eq 8.1 regime).",
    schema: [
      y: [type: :float, required: true, doc: "observation at time t"],
      x: [type: :float, required: true, doc: "position belief (order 0)"],
      v: [type: :float, required: true, doc: "velocity belief (order 1)"],
      pi_s: [type: :float, default: 10.0, doc: "precision of y (sensor)"],
      pi_f: [type: :float, default: 1.0, doc: "precision of the prior that v stays at f_prior"],
      pi_s1: [
        type: {:or, [:float, nil]},
        default: nil,
        doc: "precision of y' = [pi_s] * time^2; nil = pi_s * dt^2 / 2 (dy a one-step difference)"
      ],
      kappa: [type: :float, default: 0.5, doc: "gradient-step gain"],
      dt: [type: :float, default: 0.05],
      dy: [type: {:or, [:float, nil]}, default: nil, doc: "observed derivative y' (order-1 data)"],
      f_prior: [
        type: :float,
        default: 0.0,
        doc: "f(x) prior drift; 0 = a prior that the particle comes to rest"
      ]
    ]

  @max_substeps 10_000

  @typedoc "Where the order-1 data came from: none, a one-step difference, or the caller."
  @type dy_source :: :none | :difference | :supplied

  @type point :: %{t: float(), y: float(), x: float(), v: float(), f: float()}

  @impl true
  def run(
        %{
          y: y,
          x: x,
          v: v,
          pi_s: pi_s,
          pi_f: pi_f,
          kappa: kappa,
          dt: dt,
          f_prior: fp
        } = params,
        _ctx
      ) do
    dy = Map.get(params, :dy)
    source = if is_nil(dy), do: :none, else: :supplied
    pi_s1 = resolve_pi_s1(pi_s, dt, source, Map.get(params, :pi_s1))

    with {:ok, n} <- substeps(dt, kappa, pi_s, pi_f, pi_s1) do
      {x_new, v_new} =
        integrate(
          %{
            y: y,
            x: x,
            v: v,
            pi_s: pi_s,
            pi_f: pi_f,
            pi_s1: pi_s1,
            kappa: kappa,
            dt: dt,
            dy: dy,
            f_prior: fp
          },
          n
        )

      {:ok,
       %{
         x: x_new,
         v: v_new,
         err_sensor: x - y,
         err_dynamics: v - fp,
         # Gaussian free energy, evaluated at the RETURNED means so it matches
         # `x` / `v` (issue #28 §9).
         f: free_energy(x_new, v_new, y, dy, pi_s1, pi_s, pi_f, fp)
       }}
    end
  end

  @doc """
  The precision `pi_s1` of the order-1 data `dy`, resolved in one place for
  `run/2`, `trajectory/2` and `AgentPlane.Actions.ContinuousStep`.

    * `:none`: no order-1 data, so there is no term; returns `nil`.
    * otherwise an explicit `pi_s1` wins;
    * else `pi_s * dt^2 / 2`, the precision of a one-step difference of two
      samples with independent noise (Var = 2 sigma^2 / dt^2).  `:supplied`
      (a caller's `dy`) gets the same default: it is assumed to be such a
      difference.

      iex> AgentPlane.Skills.GeneralizedFilter.resolve_pi_s1(10.0, 0.05, :difference)
      0.0125
  """
  @spec resolve_pi_s1(number(), number(), dy_source(), number() | nil) :: number() | nil
  def resolve_pi_s1(pi_s, dt, dy_source, explicit \\ nil)
  def resolve_pi_s1(_pi_s, _dt, :none, _explicit), do: nil

  def resolve_pi_s1(_pi_s, _dt, source, explicit)
      when source in [:difference, :supplied] and is_number(explicit),
      do: explicit

  def resolve_pi_s1(pi_s, dt, source, nil) when source in [:difference, :supplied],
    do: pi_s * dt * dt / 2

  @doc """
  Number of Euler sub-steps for one call: `ceil(dt kappa max(pi_s, pi_f + pi_s1))`
  with order-1 data, `ceil(dt kappa max(pi_s, pi_f))` without (`pi_s1 = nil`),
  at least 1.  More than #{@max_substeps} is refused with a
  `Jido.Error.ValidationError` (kind `:config`).
  """
  @spec substeps(number(), number(), number(), number(), number() | nil) ::
          {:ok, pos_integer()} | {:error, Jido.Error.t()}
  def substeps(dt, kappa, pi_s, pi_f, pi_s1) do
    n =
      if is_nil(pi_s1),
        do: max(1, ceil(dt * kappa * max(pi_s, pi_f))),
        else: max(1, ceil(dt * kappa * max(pi_s, pi_f + pi_s1)))

    if n <= @max_substeps do
      {:ok, n}
    else
      {:error,
       Jido.Error.validation_error(
         "generalized_filter: one step needs #{n} Euler sub-steps (limit #{@max_substeps}); " <>
           "lower dt, kappa or the precisions",
         kind: :config,
         details: %{substeps: n, max_substeps: @max_substeps}
       )}
    end
  end

  @doc """
  `n` explicit Euler sub-steps of `h = dt / n` (see the moduledoc).  Pure;
  `run/2` calls it with `substeps/5`'s `n`.  Expects `:pi_s1` resolved (a
  number when `:dy` is present).  Returns `{x, v}`.
  """
  @spec integrate(map(), pos_integer()) :: {float(), float()}
  def integrate(
        %{y: y, x: x, v: v, pi_s: pi_s, pi_f: pi_f, kappa: kappa, dt: dt, dy: nil, f_prior: fp},
        n
      )
      when is_integer(n) and n >= 1 do
    h = dt / n

    # No order-1 data: HEAD's update, expression order kept, so this path is
    # bit-identical to the filter before issue #58.
    Enum.reduce(1..n, {x, v}, fn _, {xi, vi} ->
      ev = 0.0
      {xi + h * (vi - kappa * pi_s * (xi - y)), vi - h * kappa * pi_f * (vi - fp + ev)}
    end)
  end

  def integrate(
        %{
          y: y,
          x: x,
          v: v,
          pi_s: pi_s,
          pi_f: pi_f,
          pi_s1: pi_s1,
          kappa: kappa,
          dt: dt,
          dy: dy,
          f_prior: fp
        },
        n
      )
      when is_integer(n) and n >= 1 and is_number(pi_s1) do
    h = dt / n

    Enum.reduce(1..n, {x, v}, fn _, {xi, vi} ->
      {xi + h * (vi - kappa * pi_s * (xi - y)),
       vi - h * kappa * (pi_f * (vi - fp) + pi_s1 * (vi - dy))}
    end)
  end

  # No order-1 data: HEAD's expression, kept as it was (the third term is a
  # zero) so the no-dy F is bit-identical.
  defp free_energy(x_new, v_new, y, nil, _pi_s1, pi_s, pi_f, fp) do
    es = x_new - y
    ed = v_new - fp
    ev = 0.0
    0.5 * (pi_s * es * es + pi_f * ed * ed + pi_f * ev * ev)
  end

  defp free_energy(x_new, v_new, y, dy, pi_s1, pi_s, pi_f, fp) do
    es = x_new - y
    ed = v_new - fp
    ev = v_new - dy
    0.5 * (pi_s * es * es + pi_f * ed * ed + pi_s1 * ev * ev)
  end

  @doc """
  Run `steps` integration steps, given a caller-supplied `sampler_fn(t) -> y`.
  Returns the trajectory of (t, y_observed, x_est, v_est, f), or the first
  step's `{:error, %Jido.Error.ValidationError{}}` (see `substeps/5`).  From
  the second step on, `dy` is the one-step difference of the samples and
  `pi_s1` comes from `resolve_pi_s1/4` (option `:pi_s1`, default nil).
  Keeping the sampler as a closure preserves the Markov-blanket invariant
  (agent-plane code never reaches into the world plane directly; callers do
  the sampling and pass observations in).
  """
  @spec trajectory((float() -> float()), keyword()) :: [point()] | {:error, Jido.Error.t()}
  def trajectory(sampler_fn, opts \\ []) when is_function(sampler_fn, 1) do
    steps = Keyword.get(opts, :steps, 200)
    pi_s = Keyword.get(opts, :pi_s, 10.0)
    pi_f = Keyword.get(opts, :pi_f, 1.0)
    pi_s1 = Keyword.get(opts, :pi_s1)
    kappa = Keyword.get(opts, :kappa, 0.5)
    dt = Keyword.get(opts, :dt, 0.05)

    0..(steps - 1)//1
    |> Enum.reduce_while(%{x: 0.0, v: 0.0, y_prev: nil, acc: []}, fn k, acc ->
      t = k * dt
      y = sampler_fn.(t)
      # Order-1 data from a one-step difference of the observed signal.
      dy = if acc.y_prev, do: (y - acc.y_prev) / dt, else: nil
      source = if is_nil(dy), do: :none, else: :difference

      params = %{
        y: y,
        x: acc.x,
        v: acc.v,
        pi_s: pi_s,
        pi_f: pi_f,
        pi_s1: resolve_pi_s1(pi_s, dt, source, pi_s1),
        kappa: kappa,
        dt: dt,
        dy: dy,
        f_prior: 0.0
      }

      case run(params, %{}) do
        {:ok, r} ->
          point = %{t: t, y: y, x: r.x, v: r.v, f: r.f}
          {:cont, %{x: r.x, v: r.v, y_prev: y, acc: [point | acc.acc]}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:error, _} = error -> error
      %{acc: acc} -> Enum.reverse(acc)
    end
  end
end
