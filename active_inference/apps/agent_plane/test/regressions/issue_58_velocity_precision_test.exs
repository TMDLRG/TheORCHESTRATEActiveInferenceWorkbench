defmodule AgentPlane.Regressions.Issue58VelocityPrecisionTest do
  @moduledoc """
  #58 registered gates (`docs/decisions/audit-58-generalized-filter.md`).

  The order-1 sensory error (dy - v) is weighted by its own precision `pi_s1`, not by
  the dynamics precision `pi_f`:

      v <- v - h kappa [pi_f (v - f) + pi_s1 (v - dy)]

  so a constant measured rate gives v* = (pi_s1 dy + pi_f f) / (pi_s1 + pi_f) (HEAD
  settled at (f + dy) / 2 whatever pi_f was), and the sub-step count keeps every
  Euler multiplier in [0, 1) (HEAD's velocity multiplier reached -1 and flipped).
  Every gate passes `pi_s1` explicitly. The control is HEAD f66d07e's update, copied
  verbatim below.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.ContinuousStep
  alias AgentPlane.Skills.GeneralizedFilter, as: GF

  @moduletag issue: [58]

  @dt 0.05
  @kappa 0.5

  # ---- HEAD f66d07e GeneralizedFilter.run/2, verbatim (the control) -------------------
  defp head_run(
         %{y: y, x: x, v: v, pi_s: pi_s, pi_f: pi_f, kappa: kappa, dt: dt, f_prior: fp} =
           params
       ) do
    dy = Map.get(params, :dy)
    err_sensor = x - y
    err_dynamics = v - fp

    n = max(1, ceil(dt * kappa * max(pi_s, pi_f)))
    h = dt / n

    {x_new, v_new} =
      Enum.reduce(1..n, {x, v}, fn _, {xi, vi} ->
        ev = if is_nil(dy), do: 0.0, else: vi - dy
        {xi + h * (vi - kappa * pi_s * (xi - y)), vi - h * kappa * pi_f * (vi - fp + ev)}
      end)

    new_err_sensor = x_new - y
    new_err_dynamics = v_new - fp
    new_err_velocity = if is_nil(dy), do: 0.0, else: v_new - dy

    f =
      0.5 *
        (pi_s * new_err_sensor * new_err_sensor + pi_f * new_err_dynamics * new_err_dynamics +
           pi_f * new_err_velocity * new_err_velocity)

    %{x: x_new, v: v_new, err_sensor: err_sensor, err_dynamics: err_dynamics, f: f, n: n}
  end

  # ---- helpers -------------------------------------------------------------------------
  defp const_dy_vs(pi_s1, pi_f, dy, steps) do
    Enum.scan(1..steps, 0.0, fn _, v ->
      {:ok, r} =
        GF.run(
          %{
            y: 0.0,
            x: 0.0,
            v: v,
            pi_s: 10.0,
            pi_f: pi_f,
            pi_s1: pi_s1,
            kappa: @kappa,
            dt: @dt,
            f_prior: 0.0,
            dy: dy
          },
          %{}
        )

      r.v
    end)
  end

  defp sign_changes(vs) do
    vs
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [a, b] -> b - a end)
    |> Enum.filter(&(abs(&1) > 1.0e-12))
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(fn [a, b] -> a * b < 0 end)
  end

  defp sin3(t), do: :math.sin(3.0 * t)
  defp ydot3(t), do: 3.0 * :math.cos(3.0 * t)

  defp traj3(opts) do
    tr =
      GF.trajectory(
        &sin3/1,
        Keyword.merge([steps: 600, pi_s: 10.0, dt: @dt, kappa: @kappa], opts)
      )

    assert is_list(tr), "trajectory/2 returned #{inspect(tr)}"
    tr
  end

  # max |v| over the last 300 of 600 points
  defp late_max_v(tr), do: tr |> Enum.drop(300) |> Enum.map(&abs(&1.v)) |> Enum.max()

  # cross-correlation peak of v against the true derivative, in steps, within one period
  # of sin 3t (41.9 steps)
  defp lag(tr) do
    late = Enum.drop(tr, 300)
    Enum.max_by(0..41, fn l -> Enum.sum(for p <- late, do: p.v * ydot3(p.t - l * @dt)) end)
  end

  defp uniform(s, lo, hi) do
    {u, s} = :rand.uniform_s(s)
    {lo + (hi - lo) * u, s}
  end

  # y, x, v, dy, f in [-5, 5]; pi_s, pi_f, pi_s1 in [0.01, 200]; kappa in [0.01, 2];
  # dt in [0.001, 0.5]
  defp random_inputs(seed, count) do
    {inputs, _} =
      Enum.map_reduce(1..count, :rand.seed_s(:exsss, seed), fn _, s ->
        {y, s} = uniform(s, -5.0, 5.0)
        {x, s} = uniform(s, -5.0, 5.0)
        {v, s} = uniform(s, -5.0, 5.0)
        {dy, s} = uniform(s, -5.0, 5.0)
        {fp, s} = uniform(s, -5.0, 5.0)
        {pi_s, s} = uniform(s, 0.01, 200.0)
        {pi_f, s} = uniform(s, 0.01, 200.0)
        {pi_s1, s} = uniform(s, 0.01, 200.0)
        {kappa, s} = uniform(s, 0.01, 2.0)
        {dt, s} = uniform(s, 0.001, 0.5)

        {%{
           y: y,
           x: x,
           v: v,
           dy: dy,
           f_prior: fp,
           pi_s: pi_s,
           pi_f: pi_f,
           pi_s1: pi_s1,
           kappa: kappa,
           dt: dt
         }, s}
      end)

    inputs
  end

  # ---- T58a: the fixed point -----------------------------------------------------------
  test "T58a: constant dy = 2, f = 0, pi_f = 1: v settles at pi_s1*dy/(pi_s1 + pi_f)" do
    for {pi_s1, registered} <- [{0.0125, 0.024691}, {1.0, 1.0}, {10.0, 1.818182}] do
      v = const_dy_vs(pi_s1, 1.0, 2.0, 5000) |> List.last()
      exact = pi_s1 * 2.0 / (pi_s1 + 1.0)
      assert abs(v - registered) < 1.0e-6, "pi_s1 #{pi_s1}: v = #{v}, registered #{registered}"
      assert abs(v - exact) < 1.0e-6, "pi_s1 #{pi_s1}: v = #{v}, exact #{exact}"
    end
  end

  # ---- T58b: no sign flip --------------------------------------------------------------
  test "T58b(i): every Euler multiplier lies in [0, 1) for pi_f in 1..200" do
    for pi_s1 <- [0.0125, 10.0], pf <- 1..200 do
      pi_f = pf * 1.0
      assert {:ok, n} = GF.substeps(@dt, @kappa, 10.0, pi_f, pi_s1)
      h = @dt / n
      m_v = 1 - h * @kappa * (pi_f + pi_s1)
      m_x = 1 - h * @kappa * 10.0
      assert m_v >= 0.0 and m_v < 1.0, "pi_f #{pi_f}, pi_s1 #{pi_s1}: velocity multiplier #{m_v}"
      assert m_x >= 0.0 and m_x < 1.0, "pi_f #{pi_f}, pi_s1 #{pi_s1}: position multiplier #{m_x}"
    end
  end

  test "T58b(ii): constant dy = 1, pi_f in 1..200: v never changes direction over the last 100 steps" do
    bad =
      for pi_s1 <- [0.0125, 10.0],
          pf <- 1..200,
          vs = const_dy_vs(pi_s1, pf * 1.0, 1.0, 2000),
          c = sign_changes(Enum.take(vs, -101)),
          c > 0,
          do: {pi_s1, pf, c}

    assert bad == [], "{pi_s1, pi_f, sign changes}: #{inspect(bad)}"
  end

  # ---- T58c: amplitude while tracking --------------------------------------------------
  test "T58c: y = sin 3t, pi_s1 = 10, pi_f = 1: late max|v| = 2.47 +- 0.02" do
    amp = traj3(pi_f: 1.0, pi_s1: 10.0) |> late_max_v()
    assert abs(amp - 2.47) <= 0.02, "late max|v| = #{amp}"
  end

  # ---- T58d: raising pi_f shrinks v, it does not make v lag more -----------------------
  test "T58d: pi_f 0.5 -> 5: v's amplitude falls and its lag does not rise" do
    for pi_s1 <- [10.0, 0.0125] do
      lo = traj3(pi_f: 0.5, pi_s1: pi_s1)
      hi = traj3(pi_f: 5.0, pi_s1: pi_s1)
      {a_lo, a_hi} = {late_max_v(lo), late_max_v(hi)}
      {l_lo, l_hi} = {lag(lo), lag(hi)}
      assert a_hi < a_lo, "pi_s1 #{pi_s1}: amplitude #{a_lo} -> #{a_hi}"
      assert l_hi <= l_lo, "pi_s1 #{pi_s1}: lag #{l_lo} -> #{l_hi}"
    end
  end

  # ---- ablation: pi_s1 := pi_f with HEAD's sub-step count is HEAD ----------------------
  test "ablation: pi_s1 := pi_f with HEAD's sub-step count reproduces HEAD within 1e-12" do
    worst =
      for p <- random_inputs({58, 2, 2}, 2000), reduce: 0.0 do
        acc ->
          head = head_run(p)
          {x, v} = GF.integrate(%{p | pi_s1: p.pi_f}, head.n)
          max(acc, max(abs(x - head.x), abs(v - head.v)))
      end

    assert worst <= 1.0e-12, "max |new - HEAD| = #{worst}"
  end

  # ---- identity: the dy = nil path is HEAD bit for bit ---------------------------------
  test "identity: dy = nil, 2,000 random inputs (seed {58,1,1}): x, v, f bit-identical to HEAD" do
    edge = [
      %{
        y: 0.0,
        x: 0.0,
        v: -0.0,
        dy: nil,
        f_prior: 0.0,
        pi_s: 10.0,
        pi_f: 1.0,
        pi_s1: 1.0,
        kappa: 0.5,
        dt: 0.05
      },
      %{
        y: -0.0,
        x: -0.0,
        v: 0.0,
        dy: nil,
        f_prior: -0.0,
        pi_s: 10.0,
        pi_f: 40.0,
        pi_s1: nil,
        kappa: 0.5,
        dt: 0.05
      },
      %{
        y: 1.0,
        x: 0.0,
        v: 0.0,
        dy: nil,
        f_prior: 0.0,
        pi_s: 10.0,
        pi_f: 1.0,
        pi_s1: 0.0125,
        kappa: 0.5,
        dt: 0.1
      }
    ]

    inputs = Enum.map(random_inputs({58, 1, 1}, 2000), &%{&1 | dy: nil}) ++ edge

    diffs =
      for p <- inputs,
          {:ok, new} = GF.run(p, %{}),
          head = head_run(p),
          not (new.x === head.x and new.v === head.v and new.f === head.f and
                 new.err_sensor === head.err_sensor and new.err_dynamics === head.err_dynamics),
          do: {p, new, head}

    assert diffs == [], "#{length(diffs)} differ, first: #{inspect(List.first(diffs))}"
  end

  # ---- the sub-step cap ----------------------------------------------------------------
  test "cap: more than 10,000 sub-steps is a :config ValidationError, propagated by trajectory and ContinuousStep" do
    # dt * kappa * pi_s = 0.05 * 0.5 * 1e6 = 25,000 sub-steps (HEAD runs them all).
    big = %{
      y: 1.0,
      x: 0.0,
      v: 0.0,
      pi_s: 1.0e6,
      pi_f: 1.0,
      pi_s1: 0.0125,
      kappa: 0.5,
      dt: 0.05,
      f_prior: 0.0
    }

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             GF.run(Map.put(big, :dy, 1.0), %{})

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             GF.run(Map.put(big, :dy, nil), %{})

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             GF.trajectory(&:math.sin/1, steps: 3, pi_s: 1.0e6, pi_s1: 0.0125)

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             ContinuousStep.run(
               %{
                 y: 1.0,
                 t: 0.0,
                 dt: 0.05,
                 x: nil,
                 v: nil,
                 pi_s: 1.0e6,
                 pi_f: 1.0,
                 pi_s1: 0.0125,
                 kappa: 0.5
               },
               %{}
             )

    # the boundary: exactly 10,000 is allowed
    assert {:ok, 10_000} = GF.substeps(1.0, 1.0, 10_000.0, 1.0, nil)

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             GF.substeps(1.0, 1.0, 10_001.0, 1.0, nil)

    assert {:error, %Jido.Error.ValidationError{kind: :config}} =
             GF.substeps(1.0, 1.0, 1.0, 9_000.0, 1_001.0)
  end

  # ---- the default pi_s1 ----------------------------------------------------------------
  test "resolve_pi_s1: explicit wins, else pi_s*dt^2/2; no dy, no term" do
    assert GF.resolve_pi_s1(10.0, 0.05, :difference) == 0.0125
    assert GF.resolve_pi_s1(10.0, 0.05, :supplied) == GF.resolve_pi_s1(10.0, 0.05, :difference)
    assert GF.resolve_pi_s1(10.0, 0.05, :difference, 3.0) == 3.0
    assert GF.resolve_pi_s1(10.0, 0.05, :supplied, 3.0) == 3.0
    assert GF.resolve_pi_s1(10.0, 0.05, :none, 3.0) == nil

    base = %{
      y: 1.0,
      x: 0.2,
      v: 0.3,
      pi_s: 10.0,
      pi_f: 1.0,
      kappa: 0.5,
      dt: 0.05,
      dy: 2.0,
      f_prior: 0.0
    }

    assert GF.run(base, %{}) == GF.run(Map.put(base, :pi_s1, 0.0125), %{})

    sig = &:math.sin/1
    assert GF.trajectory(sig, steps: 50) == GF.trajectory(sig, steps: 50, pi_s1: 0.0125)

    p = %{y: 1.0, t: 0.0, dt: 0.05, x: nil, v: nil, pi_s: 10.0, pi_f: 1.0, kappa: 0.5}
    {:ok, r1} = ContinuousStep.run(p, %{})
    {:ok, r2} = ContinuousStep.run(%{p | y: 2.0, t: r1.t}, %{state: r1})
    {:ok, r2e} = ContinuousStep.run(Map.merge(p, %{y: 2.0, t: r1.t, pi_s1: 0.0125}), %{state: r1})
    assert r2 == r2e
  end
end
