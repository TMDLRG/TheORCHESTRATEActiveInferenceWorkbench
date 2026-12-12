defmodule ActiveInferenceCore.Regressions.Issue60Test do
  @moduledoc "#60: MarkovBlanket certified malformed joints as conditionally independent."
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.MarkovBlanket, as: MB

  @moduletag issue: [60]

  test "all-zero, negative, ragged, mixed-dimension, empty and unnormalised joints are rejected" do
    for bad <- [
          [[[0.0, 0.0], [0.0, 0.0]]],
          [[[0.5, -0.5], [0.5, 0.5]]],
          [[[0.25, 0.25], [0.25]], [[0.25, 0.25], [0.25, 0.25]]],
          [[[0.5, 0.5]], [[0.0, 0.0], [0.0, 0.0]]],
          [[[]]],
          [[[3.0, 4.0], [0.0, 0.0]]],
          [[[0.5, :nan], [0.25, 0.25]]]
        ] do
      assert_raise ArgumentError, fn -> MB.conditional_independence_residual(bad) end
      assert_raise ArgumentError, fn -> MB.conditionally_independent?(bad) end
    end
  end

  test "a valid independent joint still has residual 0 and a coupled one does not" do
    ind = [
      MB.independent_slice(0.5, [0.3, 0.7], [0.6, 0.4]),
      MB.independent_slice(0.5, [0.1, 0.9], [0.5, 0.5])
    ]

    assert MB.conditional_independence_residual(ind) < 1.0e-12
    assert MB.conditionally_independent?(ind)

    coupled = [[[0.5, 0.0], [0.0, 0.5]]]
    refute MB.conditionally_independent?(coupled)
  end
end
