defmodule ActiveInferenceCore.Regressions.Issue161Test do
  @moduledoc """
  #161: equation/model registry records disagreed with the implementation.

  Later checks against the book (eq. B.47's printed sign, B.40's log-determinant,
  attributions, section labels and code claims) are pinned here too.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.{Equations, Models}

  @moduletag issue: [161]

  @statuses [
    :verified_against_source,
    :verified_against_source_and_appendix,
    :corrected_apparent_erratum,
    :extracted_uncertain,
    :unavailable
  ]

  defp b47, do: Equations.fetch("eq_B_47_predictive_coding_hierarchy")

  # The normalized line that starts with the given left-hand side, without the
  # trailing LaTeX line break.
  defp latex_line(eq, lhs) do
    eq.normalized_latex
    |> String.split("\n")
    |> Enum.find(&String.contains?(&1, lhs))
    |> String.trim()
    |> String.trim_trailing("\\\\")
    |> String.trim()
  end

  test "eq_7_10 is written o ⊗ s (outcome x state), matching DirichletUpdateA / Appendix B.12" do
    eq = Equations.fetch("eq_7_10_dirichlet_update")
    assert eq.source_text_equation =~ "o_τ ⊗ s_τ"
    refute eq.source_text_equation =~ "s_τ ⊗ o_τ"
    assert eq.normalized_latex =~ "o_\\tau \\otimes s_\\tau"
  end

  test "eq_7_10 says the chapter prints s ⊗ o, and keeps bold (posterior) vs plain (prior) a" do
    eq = Equations.fetch("eq_7_10_dirichlet_update")
    assert eq.verification_notes =~ "s_τ ⊗ o_τ"
    assert eq.verification_notes =~ "B.12"
    assert eq.source_text_equation =~ "𝐚 = a + Σ_τ"
    assert eq.normalized_latex =~ "\\mathbf{a} = a + \\sum_\\tau"
    assert Enum.any?(eq.symbols, &(&1.meaning =~ "posterior"))
    assert Enum.any?(eq.symbols, &(&1.meaning =~ "prior Dirichlet"))
  end

  test "eq_4_11 and eq_4_13 state the tau = 0 ln D term, attributed to eq. B.4" do
    for id <- ["eq_4_11_vfe_linear_algebra", "eq_4_13_state_belief_update"] do
      eq = Equations.fetch(id)
      assert eq.source_text_equation =~ "ln D"
      assert eq.normalized_latex =~ "\\ln D"
      # The ln D line is not printed in 4.11 / 4.13: it is labelled as coming from B.4.
      assert eq.source_text_equation =~ "Not printed in eq. #{eq.equation_number}"
      assert eq.source_text_equation =~ "eq. B.4"
      assert eq.normalized_latex =~ "eq. B.4"
    end
  end

  test "4.13 / B.5 / 4.12 / 4.11 say the default path does not run eq. 4.13" do
    for id <- ["eq_4_13_state_belief_update", "eq_B_5_gradient_descent_states"] do
      role = Equations.fetch(id).implementation_role
      assert role =~ ":mean_field_vmp"
      assert role =~ ":marginal_message_passing"
      assert role =~ "not called from library code"
    end

    assert Equations.fetch("eq_4_12_mean_field").implementation_role =~ "exact forward filtering"
    assert Equations.fetch("eq_4_11_vfe_linear_algebra").implementation_role =~ "every policy"
  end

  test "B.47 keeps the x/v subscripts and includes the mu_v update" do
    eq = b47()
    assert eq.normalized_latex =~ "\\tilde\\mu}^{(i)}_v"
    assert eq.normalized_latex =~ "\\tilde\\Pi^{(i)}_v"
    assert eq.normalized_latex =~ "\\tilde\\Pi^{(i)}_x"
  end

  test "B.47's x-line g-term carries the v-level precision and error (book eq. B.47)" do
    assert b47().normalized_latex =~
             "\\tilde g^{(i)}\\cdot\\tilde\\Pi^{(i-1)}_v\\tilde\\varepsilon^{(i-1)}_v"
  end

  test "B.47's mu_v line ends with MINUS the own-level cause error (corrected book sign)" do
    v_line = latex_line(b47(), "\\dot{\\tilde\\mu}^{(i)}_v")
    assert String.ends_with?(v_line, "- \\tilde\\Pi^{(i)}_v\\tilde\\varepsilon^{(i)}_v")
    refute String.ends_with?(v_line, "+ \\tilde\\Pi^{(i)}_v\\tilde\\varepsilon^{(i)}_v")
  end

  test "B.47 keeps the printed '+' as printed, declares the correction, and defines its errors" do
    eq = b47()
    assert eq.verification_status == :corrected_apparent_erratum
    assert eq.source_text_equation =~ "AS PRINTED"

    printed_v_line =
      eq.source_text_equation
      |> String.split("\n")
      |> Enum.find(&String.starts_with?(&1, "μ̃̇_v^{(i)}"))
      |> String.trim()

    assert String.ends_with?(printed_v_line, "+ Π̃_v^{(i)} ε̃_v^{(i)}")
    assert eq.source_text_equation =~ "ε̃_v^{(i)} ≜ μ̃_v^{(i)} − g̃^{(i+1)}"
    assert eq.normalized_latex =~ "\\tilde\\varepsilon^{(i)}_v &\\triangleq"
    assert eq.normalized_latex =~ "\\tilde\\varepsilon^{(i)}_x \\triangleq D\\tilde\\mu^{(i)}_x"
    assert eq.verification_notes =~ "B.46"
    assert eq.symbols != []
    assert "eq_4_19_laplace_quadratic_free_energy" in eq.dependencies
  end

  # The correction itself, numerically: a scalar level-i free energy (one generalised
  # order, so D = 0) with linear g, f. The gradient flow -dF/dmu_v must equal
  # g_v*pi_lo*e_lo + f_v*pi_x*e_x - pi_v*e_v, i.e. the own-level term enters with "-".
  test "minus the gradient of the level-i free energy gives the corrected B.47 sign" do
    {g_x, g_v, f_x, f_v} = {0.7, -1.3, 0.4, 0.9}
    {pi_lo, pi_x, pi_v} = {2.0, 0.5, 3.0}
    {mu_lo, eta} = {1.1, -0.4}

    f = fn mu_x, mu_v ->
      e_lo = mu_lo - (g_x * mu_x + g_v * mu_v)
      e_x = 0.0 - (f_x * mu_x + f_v * mu_v)
      e_v = mu_v - eta
      0.5 * (pi_lo * e_lo * e_lo + pi_x * e_x * e_x + pi_v * e_v * e_v)
    end

    {mu_x, mu_v} = {0.3, 0.8}
    h = 1.0e-6
    neg_grad_v = -(f.(mu_x, mu_v + h) - f.(mu_x, mu_v - h)) / (2 * h)

    e_lo = mu_lo - (g_x * mu_x + g_v * mu_v)
    e_x = 0.0 - (f_x * mu_x + f_v * mu_v)
    e_v = mu_v - eta
    corrected = g_v * pi_lo * e_lo + f_v * pi_x * e_x - pi_v * e_v
    as_printed = g_v * pi_lo * e_lo + f_v * pi_x * e_x + pi_v * e_v

    assert_in_delta neg_grad_v, corrected, 1.0e-6
    refute abs(neg_grad_v - as_printed) < 1.0e-3
  end

  test "the continuous model is not grounded in the process equation; hybrid cites no missing record" do
    cont = Enum.find(Models.all(), &String.starts_with?(&1.model_name, "Continuous-time"))
    refute "eq_8_2_continuous_generative_process" in cont.source_basis
    assert "eq_4_19_laplace_quadratic_free_energy" in cont.source_basis
    hybrid = Enum.find(Models.all(), &(&1.type == :hybrid))
    for id <- hybrid.source_basis, do: assert(Equations.fetch(id), "missing #{id}")
    assert Equations.by_type(:hybrid) != []
  end

  test "B.40 carries the log-determinant and the direction; B.41 is the discrete Dirichlet form" do
    g = Equations.fetch("eq_B_40_bmr_gaussian")
    d = Equations.fetch("eq_B_41_bmr_dirichlet")
    assert g.equation_number == "B.40" and g.verification_status == :verified_against_source

    assert g.source_text_equation =~
             "ΔF = −½ ln |Π̃ P C̃ Σ| + ½ (μ · Pμ + η̃ · Π̃η̃ − η · Πη − μ̃ · P̃μ̃)"

    assert g.normalized_latex =~ "-\\tfrac12\\ln|\\tilde\\Pi P\\tilde C\\Sigma|"
    assert g.verification_notes =~ "reduced minus full"
    assert d.verification_notes =~ "reduced minus full"
    assert d.equation_number == "B.41" and d.verification_status == :verified_against_source
    assert d.source_text_equation =~ "α̃ = α + ã − a"
    assert d.model_type == :discrete

    for eq <- [g, d], do: assert(eq.section == "B.2.6 Bayesian Model Reduction")

    assert Equations.by_type(:hybrid) |> Enum.map(& &1.id) == ["eq_B_40_bmr_gaussian"]
  end

  test "eq. 2.6: minus signs sit outside the underbraces" do
    latex = Equations.fetch("eq_2_6_expected_free_energy").normalized_latex
    assert latex =~ "G(\\pi) = -\\underbrace{\\mathbb{E}"
    refute latex =~ "\\underbrace{-"
  end

  test "eq. 4.19 is registered with the three precision-weighted errors" do
    eq = Equations.fetch("eq_4_19_laplace_quadratic_free_energy")
    assert eq.equation_number == "4.19"
    assert eq.section == "4.5.1 A Generative Model for Predictive Coding"
    assert eq.source_text_equation =~ "ε̃_y · Π̃_y ε̃_y + ε̃_x · Π̃_x ε̃_x + ε̃_v · Π̃_v ε̃_v"
    assert eq.source_text_equation =~ "Dμ̃_x − f̃(μ̃_x, μ̃_v)"
  end

  test "section labels match the book's headings" do
    for {id, section} <- [
          {"eq_2_1_bayes_rule", "2.2 Perception as Inference"},
          {"eq_2_2_marginal_likelihood", "2.2 Perception as Inference"},
          {"eq_2_3_kl_divergence", "2.2 Perception as Inference"},
          {"eq_3_1_entropy_surprise",
           "3.3.1 Surprise Minimization as a Hamiltonian Principle of Least Action"}
        ] do
      assert Equations.fetch(id).section == section, id
    end
  end

  test "metadata no longer overstates the book or the code" do
    assert Equations.fetch("eq_4_6_pomdp_prior_over_states").verification_notes =~ "T−1"

    assert Equations.fetch("eq_4_7_policy_prior_and_efe").source_text_equation =~
             "Q̃(o_τ, s_τ | π) ≜"

    v =
      Enum.find(Equations.fetch("eq_8_1_continuous_generative_model").symbols, &(&1.name == "v"))

    refute v.meaning =~ "role of π"

    refute Equations.fetch("eq_B_7_policy_prior_with_habit").implementation_role =~ "toggle"
    refute Equations.fetch("eq_7_8_info_gain").implementation_role =~ "Used by the UI telemetry"
  end

  test "every record uses a documented verification status" do
    for eq <- Equations.all(), do: assert(eq.verification_status in @statuses, eq.id)
  end
end
