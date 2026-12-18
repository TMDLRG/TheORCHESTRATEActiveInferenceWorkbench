defmodule AgentPlane.Regressions.Issue11PreferenceCTest do
  @moduledoc """
  #11 note: `ExpectedFreeEnergy` takes `preference_c` as a probability
  distribution, while the project's `c` (`bundle.c`, `c_log`) is a log
  preference vector. The parameter keeps its name; its schema and moduledoc say
  what it is and how to convert, and the conversion they name is checked here.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.Skills.ExpectedFreeEnergy

  @moduletag issue: [11]

  defp g(a, s, c) do
    {:ok, r} =
      ExpectedFreeEnergy.run(
        %{
          predicted_states: s,
          a_matrix: a,
          preference_c: c,
          epistemic_weight: 1.0,
          pragmatic_weight: 1.0
        },
        %{}
      )

    r.g
  end

  test "the schema and moduledoc say preference_c is probabilities, not log C" do
    doc = ExpectedFreeEnergy.schema() |> Keyword.fetch!(:preference_c) |> Keyword.fetch!(:doc)
    assert doc =~ "PROBABILITIES"
    assert doc =~ "not the log-preference"
    assert doc =~ "Math.softmax(c_log)"

    {:docs_v1, _, _, _, %{"en" => moduledoc}, _, _} = Code.fetch_docs(ExpectedFreeEnergy)
    assert moduledoc =~ "**probability distribution**"
    assert moduledoc =~ "ActiveInferenceCore.Math.softmax(c_log)"
    assert moduledoc =~ "raises `ArgumentError`"
  end

  test "a bundle's log C converted with Math.softmax gives the production EFE" do
    a = [[0.7, 0.2, 0.1], [0.2, 0.6, 0.3], [0.1, 0.2, 0.6]]
    s = [0.2, 0.5, 0.3]
    # Stored the way bundles store C: log softmax(logits).
    c_log = [2.0, -1.0, 0.5] |> M.softmax() |> Enum.map(&:math.log/1)
    production = DT.expected_free_energy([s], a, c_log).total

    assert_in_delta g(a, s, M.softmax(c_log)), production, 1.0e-9

    # The documented mistake, passing log C as if it were probabilities, is refused.
    assert_raise ArgumentError, ~r/probability vector/, fn -> g(a, s, c_log) end
  end
end
