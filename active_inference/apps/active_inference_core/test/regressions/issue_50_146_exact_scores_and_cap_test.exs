defmodule ActiveInferenceCore.Regressions.Issue50And146Test do
  @moduledoc """
  Gates registered in `active_inference/docs/decisions/audit-50-146-inference.md`
  (lab-team review of 17 December 2026).

  #50: the 1e-16 floor made F 36.84 where -ln p(o) = 690.78, and a habit prior of 1e-30
  acted as 1e-16. F (the objective) keeps the floor; F_exact (report-only) uses exact
  logs and must never fall below -ln p(o); ln E is exact.

  #146: one library sweep cap (64) and a sweep that reports how it ended, so Plan can
  score Perceive's converged chains as they are.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [50, 146]

  defp counterexample(path) do
    %{
      a: [[1.0, 0.0], [0.0, 1.0]],
      b: %{s: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, 0.0],
      d: [1.0e-300, 1.0],
      e: nil,
      policies: [[:s]],
      horizon: 1,
      action_selection: :argmax,
      inference_path: path
    }
  end

  describe "#50 F_exact (report-only) and exact ln E" do
    for path <- [:marginal_message_passing, :mean_field_vmp] do
      test "T50f: through choose_action, F_exact >= -ln p(o) on #{path}" do
        r = DT.choose_action(counterexample(unquote(path)), %{}, [[1.0, 0.0]], 0)
        neg_ln_p = -:math.log(1.0e-300)
        assert [f_exact] = r.f_exact
        assert f_exact >= neg_ln_p - 1.0e-9
        # The objective is unchanged (floored): it is NOT a bound here.
        assert [f] = r.f
        assert f < neg_ln_p
      end
    end

    test "T50b: on 300 random models with entries down to 1e-40, F_exact >= -ln p(o) at the engine's posterior" do
      :rand.seed(:exsss, {50, 1, 1})
      tiny = fn -> :math.pow(10.0, -40.0 * :rand.uniform()) end

      col = fn n ->
        v = for(_ <- 1..n, do: tiny.())
        s = Enum.sum(v)
        Enum.map(v, &(&1 / s))
      end

      mat = fn rows, cols -> M.transpose(for _ <- 1..cols, do: col.(rows)) end

      for path <- [:marginal_message_passing, :mean_field_vmp], _ <- 1..150 do
        a = mat.(3, 3)
        d = col.(3)
        o = :rand.uniform(3) - 1
        obs = for i <- 0..2, do: if(i == o, do: 1.0, else: 0.0)

        bundle = %{
          a: a,
          b: %{x: mat.(3, 3), y: mat.(3, 3)},
          c: [0.0, 0.0, 0.0],
          d: d,
          e: nil,
          policies: [[:x, :y], [:y, :x], [:x, :x], [:y, :y]],
          horizon: 2,
          action_selection: :argmax,
          inference_path: path
        }

        p_o = M.dot(Enum.at(a, o), d)
        r = DT.choose_action(bundle, %{}, [obs], 0)
        # T * n * 1e-16 for the floored mean-field messages, plus float slack.
        slack = 3 * 3 * 1.0e-16 + 1.0e-9

        for f_exact <- r.f_exact do
          assert f_exact >= -:math.log(p_o) - slack,
                 "#{path}: F_exact #{f_exact} < -ln p(o) #{-:math.log(p_o)}"
        end
      end
    end

    test "arm (ii): a habit prior of 1e-30 acts as 1e-30" do
      [pi0, pi1] =
        DT.policy_posterior([0.0, 0.0], [-20.0, 0.0], [1.0e-30, 1.0], temperature: 1.0)

      expected = :math.exp(:math.log(1.0e-30) + 20.0)
      assert_in_delta pi0 / expected, 1.0, 1.0e-6
      assert_in_delta pi1, 1.0, 1.0e-12
    end

    test "arm (ii): where every E >= 1e-16 the habit log is bit-identical to the floored one" do
      :rand.seed(:exsss, {50, 2, 2})

      for _ <- 1..200 do
        e = for _ <- 1..6, do: :math.pow(10.0, -16.0 * :rand.uniform())
        assert DT.log_habit(e) === M.log_eps(e)
      end
    end

    test "log_exact: exact for tiny positives, -744.44 for an exact zero, refuses negatives" do
      assert M.log_exact([1.0e-300]) == [:math.log(1.0e-300)]
      assert_in_delta hd(M.log_exact([0.0])), -744.44, 0.01
      assert_raise ArgumentError, fn -> M.log_exact([-0.5]) end
    end
  end

  describe "#146 one cap, a sweep that reports how it ended" do
    test "the library cap is 64" do
      assert DT.inference_max_iters() == 64
    end

    test "sweep_state_beliefs/8 returns exactly the beliefs of the stats version" do
      b = counterexample(:mean_field_vmp)
      beliefs = DT.fresh_beliefs(b)
      args = [beliefs, b.policies, b.b, b.a, [[1.0, 0.0]], b.d, 64]
      opts = [inference_path: :mean_field_vmp, tol: DT.inference_tol()]

      {with_stats, stats} = apply(DT, :sweep_state_beliefs_with_stats, args ++ [opts])
      assert with_stats === apply(DT, :sweep_state_beliefs, args ++ [opts])
      assert stats.converged? and stats.passes >= 1 and stats.max_delta <= DT.inference_tol()

      # A cap of 1 on a sweep that is still moving is reported as not converged.
      {_, capped} =
        DT.sweep_state_beliefs_with_stats(
          DT.fresh_beliefs(%{b | d: [0.5, 0.5]}),
          b.policies,
          %{s: [[0.6, 0.4], [0.4, 0.6]]},
          [[0.9, 0.2], [0.1, 0.8]],
          [[1.0, 0.0]],
          [0.5, 0.5],
          1,
          inference_path: :mean_field_vmp,
          tol: 0.0
        )

      assert capped == %{passes: 1, converged?: false, max_delta: capped.max_delta}
    end

    test "choose_action/5 scores the given chains as they are, and /4 still sweeps" do
      b = %{counterexample(:mean_field_vmp) | d: [0.5, 0.5], a: [[0.9, 0.2], [0.1, 0.8]]}
      raw = DT.fresh_beliefs(b)
      stamp = %{t: 0, passes: 3, converged?: true, fingerprint: 0}

      as_is = DT.choose_action(b, raw, [[1.0, 0.0]], 0, warm: {:scored_as_is, stamp})
      assert as_is.beliefs === raw
      assert as_is.telemetry.sweep.mode == :scored_as_is

      swept = DT.choose_action(b, raw, [[1.0, 0.0]], 0)
      assert swept.telemetry.sweep.mode == :resweep
      refute swept.beliefs === raw

      # A stamp that did not converge never skips the sweep.
      unconverged = %{stamp | converged?: false}
      again = DT.choose_action(b, raw, [[1.0, 0.0]], 0, warm: {:scored_as_is, unconverged})
      assert again.beliefs === swept.beliefs
    end
  end
end
