defmodule AgentPlane.Regressions.SkillTermNamesTest do
  @moduledoc """
  The free-energy skills use the book's names for their terms (eq. 2.5, 2.6):
  E_Q[ln P(y, x)] is the negative energy, not accuracy; E[H(o|s)] is the expected
  ambiguity and KL[q(o) || C] the risk, not epistemic and pragmatic value. The old
  keys stay, with the same numbers, for callers that read them.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Skills.{ExpectedFreeEnergy, VariationalFreeEnergy}

  test "VariationalFreeEnergy reports negative_energy; accuracy is the same number, kept" do
    q = [0.2, 0.5, 0.3]
    log_p_xy = [-1.2, -0.4, -2.5]
    {:ok, r} = VariationalFreeEnergy.run(%{q: q, log_p_xy: log_p_xy}, %{})

    expected = Enum.zip_with(q, log_p_xy, &(&1 * &2)) |> Enum.sum()
    assert_in_delta r.negative_energy, expected, 1.0e-12
    assert r.accuracy == r.negative_energy
    assert_in_delta r.f, -r.negative_energy - r.entropy, 1.0e-12
  end

  test "ExpectedFreeEnergy reports ambiguity and risk; epistemic / pragmatic are kept aliases" do
    {:ok, r} =
      ExpectedFreeEnergy.run(
        %{
          predicted_states: [0.3, 0.7],
          a_matrix: [[0.9, 0.1], [0.1, 0.9]],
          preference_c: [0.1, 0.9],
          epistemic_weight: 1.0,
          pragmatic_weight: 1.0
        },
        %{}
      )

    assert r.epistemic == r.ambiguity
    assert r.pragmatic == r.risk
    assert_in_delta r.g, r.ambiguity + r.risk, 1.0e-12
    assert r.information_gain >= 0.0
  end

  test "the docs name the terms as the book does" do
    {:docs_v1, _, _, _, %{"en" => efe_doc}, _, _} = Code.fetch_docs(ExpectedFreeEnergy)
    {:docs_v1, _, _, _, %{"en" => vfe_doc}, _, _} = Code.fetch_docs(VariationalFreeEnergy)

    refute efe_doc =~ "**Epistemic (`epistemic`)** — the *ambiguity*"
    assert efe_doc =~ "kept under their old keys for compatibility"
    assert vfe_doc =~ "negative energy"
    assert vfe_doc =~ "kept under its old key"
    assert ExpectedFreeEnergy.description() =~ "ambiguity and risk"
  end
end
