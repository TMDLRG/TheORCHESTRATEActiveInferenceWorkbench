defmodule WorkbenchWeb.Regressions.SessionGlossaryEq419PrecisionTest do
  @moduledoc """
  The chapter-8 session `s2_eq_4_19`, the glossary entry for Eq. 4.19 and the
  Free Energy Forge lab called the precisions of Eq. 4.19 "negative (inverse)
  Hessians at the mode". That mixes up two quantities. The Π̃ that weight the
  prediction errors in 4.19 are the precisions of the model's fluctuations
  (book eq. B.43; the registry's symbol list says so too). The curvature of
  −ln p at the mode is the posterior precision of the Laplace approximation
  (B.42), which weights no error in 4.19.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Equations
  alias WorkbenchWeb.Book.{Glossary, Sessions}

  @repo Path.expand("../../../../..", __DIR__)

  defp explains_the_two_precisions(text) do
    refute text =~ ~r/precisions?\s+(are|is)\s+(the\s+)?negative\s+(inverse\s+)?Hessians?/i
    refute text =~ ~r/Π\S*\s+are\s+(the\s+)?negative\s+Hessians?/i
    assert text =~ "fluctuation", "names the fluctuations the Π̃ belong to"
    assert text =~ "posterior precision", "names the other quantity"
    assert text =~ "curvature"
    assert text =~ "B.42" and text =~ "B.43"
  end

  test "the registry's symbol list is the reference: Π̃ are the fluctuations' precisions" do
    eq = Equations.fetch("eq_4_19_laplace_quadratic_free_energy")
    pi = Enum.find(eq.symbols, &String.starts_with?(&1.name, "Π̃"))
    assert pi.meaning =~ "precisions of the three fluctuations"
    assert "eq_B_42_laplace_free_energy_continuous" in eq.dependencies
  end

  test "session s2_eq_4_19 tells the fluctuation precisions from the posterior precision" do
    session = Sessions.find(8, "s2_eq_4_19")
    explains_the_two_precisions(session.path_text.derivation)
  end

  test "the glossary entry for Eq. 4.19 tells them apart too" do
    entry = Glossary.get("free-energy-4.19")
    explains_the_two_precisions(entry.phd)
  end

  test "the Free Energy Forge lab, both copies, no longer calls Π the Hessian" do
    for path <- [
          "learninglabs/free_energy_forge_eq419.html",
          "active_inference/apps/workbench_web/priv/static/learninglabs/free_energy_forge_eq419.html"
        ] do
      html = File.read!(Path.join(@repo, path))
      refute html =~ "Π are negative Hessians", path
      refute html =~ "Precisions enter via the negative Hessian", path
      refute html =~ "'Π':'−H[q]", path
      assert html =~ "Π are the precisions of the sensory, flow and cause fluctuations", path
    end
  end
end
