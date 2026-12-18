defmodule WorkbenchWeb.Regressions.Issue59PcPriorRecipesTest do
  @moduledoc """
  #59 leftover: `PredictiveCodingPass` infers the level-2 mean unless `prior: true`
  holds it fixed, and the default is `prior: false`. The top-down-prior recipe showed
  the precision-weighted equilibrium `(pi_1 y + pi_2 mu_2)/(pi_1 + pi_2)` but never said
  to switch prior mode on, so following it gave `mu_1 = mu_2 = y` instead.

  Every recipe that runs the pass must declare the mode (`runtime.pc_prior`), and what
  it promises must happen when the pass is run in that mode.
  """
  use ExUnit.Case, async: true

  @moduletag issue: 59

  alias AgentPlane.Actions.PredictiveCodingPass
  alias WorkbenchWeb.Cookbook.Loader

  defp pc_recipes do
    Loader.list()
    |> Enum.filter(&("predictive_coding_pass" in get_in(&1, ["runtime", "actions_used"])))
  end

  defp final_mu1(y, mu2, pi1, pi2, prior?) do
    # A stable step for both modes (lambda_max <= pi_1 + 2 pi_2 here).
    lr = 1.0 / (pi1 + 2 * pi2) / 2
    %{mus: mus} = PredictiveCodingPass.sweep(y, 0.0, mu2, pi1, pi2, lr, 4_000, prior?)
    mus |> List.last() |> elem(0)
  end

  test "every recipe that runs predictive_coding_pass declares runtime.pc_prior" do
    recipes = pc_recipes()
    assert length(recipes) >= 5

    for r <- recipes do
      assert is_boolean(r["runtime"]["pc_prior"]), "#{r["slug"]}: runtime.pc_prior missing"
    end
  end

  test "a recipe without pc_prior fails mix cookbook.validate" do
    r = Loader.get("predictive-coding-top-down-prior")
    bad = update_in(r, ["runtime"], &Map.delete(&1, "pc_prior"))
    assert {:error, errs} = Mix.Tasks.Cookbook.Validate.validate_recipe(bad)
    assert Enum.any?(errs, &(&1 =~ "pc_prior"))
  end

  test "top-down prior: in the declared mode mu_1 reaches the displayed formula" do
    r = Loader.get("predictive-coding-top-down-prior")
    prior? = r["runtime"]["pc_prior"]
    assert prior? == true
    assert r["orchestrate"]["context"] =~ "prior: true"

    for pi1 <- [0.5, 2.0], pi2 <- [0.5, 5.0] do
      formula = (pi1 * 1.0 + pi2 * -1.0) / (pi1 + pi2)
      assert_in_delta final_mu1(1.0, -1.0, pi1, pi2, prior?), formula, 1.0e-6
    end

    # The illusion the recipe promises: closer to mu_2 than to y.
    mu1 = final_mu1(1.0, -1.0, 0.5, 5.0, prior?)
    assert abs(mu1 - -1.0) < abs(mu1 - 1.0)

    # And the other mode really does end at y, as the recipe now says.
    assert_in_delta final_mu1(1.0, -1.0, 0.5, 5.0, false), 1.0, 1.0e-3
  end

  test "precision gates error: high pi_1 follows y, high pi_2 holds mu_1 near mu_2" do
    r = Loader.get("predictive-coding-precision-gates-error")
    prior? = r["runtime"]["pc_prior"]
    assert prior? == true

    near_y = final_mu1(1.0, -1.0, 10.0, 1.0, prior?)
    near_prior = final_mu1(1.0, -1.0, 1.0, 10.0, prior?)
    assert abs(near_y - 1.0) < abs(near_y - -1.0)
    assert abs(near_prior - -1.0) < abs(near_prior - 1.0)
  end
end
