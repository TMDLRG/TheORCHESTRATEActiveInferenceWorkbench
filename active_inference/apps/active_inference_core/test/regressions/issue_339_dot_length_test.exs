defmodule ActiveInferenceCore.Regressions.Issue339DotLengthTest do
  @moduledoc "#339: `Math.dot/2` must reject vectors of different lengths, not truncate."
  use ExUnit.Case, async: true
  @moduletag issue: [339]

  alias ActiveInferenceCore.Math, as: M

  for {a, b} <- [{[1.0], [1.0, 2.0]}, {[1.0, 2.0], [1.0]}, {[], [1.0]}, {[1.0], []}] do
    test "dot(#{inspect(a)}, #{inspect(b)}) raises" do
      assert_raise ArgumentError, ~r/equal length/, fn ->
        M.dot(unquote(a), unquote(b))
      end
    end
  end

  test "equal lengths, including empty, still multiply" do
    assert M.dot([1.0, 2.0], [3.0, 4.0]) == 11.0
    assert M.dot([], []) == 0
  end
end
