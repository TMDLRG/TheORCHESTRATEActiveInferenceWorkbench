defmodule ActiveInferenceCore.Regressions.Issue161Test do
  @moduledoc "#161: equation/model registry records disagreed with the implementation."
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.{Equations, Models}

  @moduletag issue: [161]

  test "eq_7_10 is written o ⊗ s (outcome x state), matching DirichletUpdateA / Appendix B.12" do
    eq = Equations.fetch("eq_7_10_dirichlet_update")
    assert eq.source_text_equation =~ "o_τ ⊗ s_τ"
    refute eq.source_text_equation =~ "s_τ ⊗ o_τ"
    assert eq.normalized_latex =~ "o_\\tau \\otimes s_\\tau"
  end

  test "eq_4_11 and eq_4_13 state the tau = 0 ln D term" do
    for id <- ["eq_4_11_vfe_linear_algebra", "eq_4_13_state_belief_update"] do
      eq = Equations.fetch(id)
      assert eq.source_text_equation =~ "ln D"
      assert eq.normalized_latex =~ "\\ln D"
    end
  end

  test "B.47 keeps the x/v subscripts and includes the mu_v update" do
    eq = Equations.fetch("eq_B_47_predictive_coding_hierarchy")
    assert eq.normalized_latex =~ "\\tilde\\mu}^{(i)}_v"
    assert eq.normalized_latex =~ "\\tilde\\Pi_v"
    assert eq.normalized_latex =~ "\\tilde\\Pi_x"
  end

  test "the continuous model is not grounded in the process equation; hybrid cites no missing record" do
    cont = Enum.find(Models.all(), &String.starts_with?(&1.model_name, "Continuous-time"))
    refute "eq_8_2_continuous_generative_process" in cont.source_basis
    hybrid = Enum.find(Models.all(), &(&1.type == :hybrid))
    for id <- hybrid.source_basis, do: assert(Equations.fetch(id), "missing #{id}")
    assert Equations.by_type(:hybrid) != []
  end
end
