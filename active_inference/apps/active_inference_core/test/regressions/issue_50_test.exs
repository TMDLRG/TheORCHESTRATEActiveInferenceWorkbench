defmodule ActiveInferenceCore.Regressions.Issue50Test do
  @moduledoc """
  #50: numerical primitives broke their contracts at the edges (overflow in
  normalise/precision_weight, wrong-length one_hot/uniform, a zero habit prior
  that could still win the posterior, KL with disjoint support reported as a
  finite number).

  Note on scope: BEAM floats cannot represent -inf, so `log_eps` keeps its
  documented 1e-16 floor (the UNI-ruled mean-field messages depend on it).
  `kl_checked/2` is the exact variant that reports +inf.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [50]

  describe "normalise/1" do
    test "subnormal sums do not overflow 1/sum" do
      [x, y] = M.normalise([1.0e-310, 3.0e-310])
      assert_in_delta x, 0.25, 1.0e-9
      assert_in_delta y, 0.75, 1.0e-9
    end

    test "huge values do not overflow the sum" do
      assert M.normalise([1.0e308, 1.0e308]) == [0.5, 0.5]
    end

    test "ordinary and degenerate inputs are unchanged" do
      assert M.normalise([1.0, 3.0]) == [0.25, 0.75]
      assert M.normalise([0.0, 0.0]) == [0.5, 0.5]
      assert M.normalise([]) == []
    end
  end

  describe "precision_weight/2" do
    test "a large gamma neither raises nor falls back to the unsharpened matrix" do
      m = [[0.6], [0.4]]

      for g <- [1400, 1.0e4, 1.0e6] do
        [[hi], [lo]] = M.precision_weight(m, g)
        assert_in_delta hi, 1.0, 1.0e-12, "gamma=#{g}"
        assert_in_delta lo, 0.0, 1.0e-12, "gamma=#{g}"
      end
    end

    test "columns stay distributions and small gamma flattens" do
      m = [[0.9, 0.2], [0.1, 0.8]]
      out = M.precision_weight(m, 1.0e-9)
      for col <- M.transpose(out), do: assert_in_delta(Enum.sum(col), 1.0, 1.0e-9)
      [[a, _], [b, _]] = out
      assert_in_delta a, b, 1.0e-6
    end

    test "point masses stay point masses" do
      assert M.precision_weight([[1.0], [0.0]], 7.0) == [[1.0], [0.0]]
    end
  end

  describe "edge shapes" do
    test "one_hot/2 and uniform/1 with n = 0" do
      assert M.one_hot(0, 0) == []
      assert M.uniform(0) == []
      assert M.one_hot(3, 1) == [0.0, 1.0, 0.0]
      assert M.uniform(4) == [0.25, 0.25, 0.25, 0.25]
    end
  end

  describe "policy_posterior/4 habit prior" do
    test "a zero habit prior makes a policy impossible, whatever its G" do
      assert DT.policy_posterior([0.0, 0.0], [-1000.0, 0.0], [0.0, 1.0]) == [0.0, 1.0]
    end

    test "all-zero habit prior falls back to a flat prior instead of crashing" do
      p = DT.policy_posterior([0.0, 0.0], [0.0, 0.0], [0.0, 0.0])
      assert_in_delta Enum.sum(p), 1.0, 1.0e-12
    end

    test "nil and positive priors are unchanged" do
      assert_in_delta hd(DT.policy_posterior([0.0, 0.0], [0.0, 0.0], nil)), 0.5, 1.0e-12
      [x, y] = DT.policy_posterior([0.0, 0.0], [0.0, 0.0], [0.25, 0.75])
      assert_in_delta x, 0.25, 1.0e-9
      assert_in_delta y, 0.75, 1.0e-9
    end
  end

  describe "kl_checked/2" do
    test "disjoint support is +infinity, not a finite floor artefact" do
      assert M.kl_checked([1.0, 0.0], [0.0, 1.0]) == :infinity
      # the floored legacy kl/2 stays finite (documented bound)
      assert is_float(M.kl([1.0, 0.0], [0.0, 1.0]))
    end

    test "overlapping support equals the analytic KL" do
      q = [0.3, 0.7]
      p = [0.5, 0.5]
      expected = 0.3 * :math.log(0.3 / 0.5) + 0.7 * :math.log(0.7 / 0.5)
      assert_in_delta M.kl_checked(q, p), expected, 1.0e-12
      assert_in_delta M.kl_checked([1.0, 0.0], [0.5, 0.5]), :math.log(2), 1.0e-12
    end
  end
end
