defmodule WorkbenchWeb.Regressions.RegistryCitationsTest do
  @moduledoc """
  Curriculum and cookbook citations of book equations point at the right equation
  and at a registry record: eq. 4.19 is registered (the Free Energy Forge lab and
  session 8/s2_eq_4_19 teach it), recipes no longer cite B.22 (a step in the
  argument for the expected-free-energy policy prior, not the G they use), and the
  habit glossary entry matches eq. B.7.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Equations
  alias WorkbenchWeb.Book.{Chapters, Glossary, Sessions}
  alias WorkbenchWeb.Cookbook.{Loader, Refs}
  alias WorkbenchWeb.LearningCatalog

  test "every equation a recipe cites resolves to a registry record" do
    recipes = Loader.list()
    assert length(recipes) == 51

    for r <- recipes, ref <- List.wrap(r["equation_refs"]) do
      assert Refs.equation_record(ref), "#{r["slug"]} cites #{ref}, which is not in the registry"
      refute ref == "eq-b-22", "#{r["slug"]} still cites B.22"
    end
  end

  test "the sophisticated-planning recipes cite the summed G of eq. B.30" do
    for slug <-
          ~w(sophisticated-plan-commitment sophisticated-plan-partial-observability sophisticated-plan-prune sophisticated-plan-tree-search sophisticated-plan-vs-naive planning-horizon-depth pomdp-deceptive-plan-depth) do
      assert "eq-b-30" in Loader.get(slug)["equation_refs"], slug
    end
  end

  test "eq. 4.19 is registered and is what the Forge lab, chapter 4 and session s2 point at" do
    assert %{equation_number: "4.19"} = Equations.fetch("eq_4_19_laplace_quadratic_free_energy")

    assert "eq_4_19_laplace_quadratic_free_energy" in LearningCatalog.find("free-energy-forge").equations

    assert "4.19" in Chapters.get(4).equations

    session = Sessions.find(8, "s2_eq_4_19")
    assert Enum.any?(session.workbench, &(&1.label == "Eq. 4.19 record"))
  end

  test "the habit glossary entry says ln E enters the policy prior, not E = ln P(π)" do
    entry = Glossary.get("policy-prior")
    refute entry.adult =~ "E = ln P(π)"
    assert entry.adult =~ "σ(ln E − G)"
    refute entry.phd =~ "+ E)"
  end
end
