defmodule AgentPlane.Skills.GeneralizedFilter do
  @moduledoc """
  Continuous-time generalized-coordinate filter.  G4 (RUNTIME_GAPS.md).

  State is carried in generalised coordinates up to 2 orders -- position
  `x` and velocity `x'`.  One step of the filter predicts via the shift
  operator D and updates via precision-weighted prediction errors:

      x   <- x  + dt * (x' - kappa * pi_s * (x - y))
      x'  <- x' - dt * kappa * pi_f * ((x' - f(x)) + (x' - dy))

  The velocity coordinate relaxes toward the dynamics prior `f(x)` (here the constant
  `:f_prior`, default 0: a free particle) and, when the caller supplies the observed
  derivative `dy`, toward the data. There is NO `f'(x)` coupling term (the earlier text
  promised one; the filter is first-order-prior only, issue #28 §5): a coasting
  particle's velocity decays at the rate `kappa * pi_f`, it does not persist.

  ## Velocity data and stability (issue #58)

  When the caller supplies the observed derivative `dy` (order-1 data), the
  velocity error includes the order-1 sensory term `dy - v`, so `pi_f` actually
  matters (it used to scale only `v - f_prior`, leaving `v` at exactly 0):

      v <- v - dt * kappa * pi_f * ((v - f_prior) - (dy - v))

  Explicit Euler is only stable while `h * kappa * max(pi_s, pi_f) <= 1` (the
  per-coordinate amplification is `1 - h * kappa * pi`). A step that would
  violate that is split into equal sub-steps, so a large `pi_s * dt` (e.g. the
  `continuous-precision-tradeoff` recipe's 100 * 0.05) stays bounded instead of
  diverging to ~1e100.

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
      pi_s: [type: :float, default: 10.0, doc: "sensor precision"],
      pi_f: [type: :float, default: 1.0, doc: "dynamics precision"],
      kappa: [type: :float, default: 0.5, doc: "learning rate"],
      dt: [type: :float, default: 0.05],
      dy: [type: {:or, [:float, nil]}, default: nil, doc: "observed derivative y' (order-1 data)"],
      f_prior: [type: :float, default: 0.0, doc: "f(x) prior drift; 0 = free particle"]
    ]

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
    err_sensor = x - y
    err_dynamics = v - fp

    # Sub-step so the explicit Euler update is stable (see moduledoc).
    n = max(1, ceil(dt * kappa * max(pi_s, pi_f)))
    h = dt / n

    {x_new, v_new} =
      Enum.reduce(1..n, {x, v}, fn _, {xi, vi} ->
        ev = if is_nil(dy), do: 0.0, else: vi - dy
        {xi + h * (vi - kappa * pi_s * (xi - y)), vi - h * kappa * pi_f * (vi - fp + ev)}
      end)

    # Gaussian free energy approximation, evaluated at the RETURNED means so it
    # matches `x` / `v` (issue #28 §9).
    new_err_sensor = x_new - y
    new_err_dynamics = v_new - fp
    new_err_velocity = if is_nil(dy), do: 0.0, else: v_new - dy

    f =
      0.5 *
        (pi_s * new_err_sensor * new_err_sensor + pi_f * new_err_dynamics * new_err_dynamics +
           pi_f * new_err_velocity * new_err_velocity)

    {:ok,
     %{
       x: x_new,
       v: v_new,
       err_sensor: err_sensor,
       err_dynamics: err_dynamics,
       f: f
     }}
  end

  @doc """
  Run `n` integration steps, given a caller-supplied `sampler_fn(t) -> y`.
  Returns the trajectory of (t, y_observed, x_est, v_est, f).  Keeping the
  sampler as a closure preserves the Markov-blanket invariant (agent-plane
  code never reaches into the world plane directly; callers do the
  sampling and pass observations in).
  """
  @spec trajectory((float() -> float()), keyword()) :: [
          %{t: float(), y: float(), x: float(), v: float(), f: float()}
        ]
  def trajectory(sampler_fn, opts \\ []) when is_function(sampler_fn, 1) do
    steps = Keyword.get(opts, :steps, 200)
    pi_s = Keyword.get(opts, :pi_s, 10.0)
    pi_f = Keyword.get(opts, :pi_f, 1.0)
    kappa = Keyword.get(opts, :kappa, 0.5)
    dt = Keyword.get(opts, :dt, 0.05)

    Enum.reduce(0..(steps - 1)//1, %{x: 0.0, v: 0.0, y_prev: nil, acc: []}, fn k, acc ->
      t = k * dt
      y = sampler_fn.(t)
      # Order-1 data from a finite difference of the observed signal.
      dy = if acc.y_prev, do: (y - acc.y_prev) / dt, else: nil

      {:ok, r} =
        run(
          %{
            y: y,
            x: acc.x,
            v: acc.v,
            pi_s: pi_s,
            pi_f: pi_f,
            kappa: kappa,
            dt: dt,
            dy: dy,
            f_prior: 0.0
          },
          %{}
        )

      %{
        x: r.x,
        v: r.v,
        y_prev: y,
        acc: acc.acc ++ [%{t: t, y: y, x: r.x, v: r.v, f: r.f}]
      }
    end)
    |> Map.fetch!(:acc)
  end
end
