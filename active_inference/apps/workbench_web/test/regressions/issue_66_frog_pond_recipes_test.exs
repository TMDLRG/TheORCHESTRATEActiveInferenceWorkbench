defmodule WorkbenchWeb.Regressions.Issue66FrogPondRecipesTest do
  @moduledoc """
  #66 leftover: frog_pond's goal cue points the wrong way on 25% of cues, but the
  `multimodal-cue-combination` recipe still said "the channels agree by construction",
  and four of the five frog_pond recipes built their model with the default cue
  reliability of 0.9 rather than the world's 0.75.
  """
  use ExUnit.Case, async: true

  @moduletag issue: 66

  alias WorkbenchWeb.Cookbook.Loader

  defp frog_pond_recipes,
    do: Enum.filter(Loader.list(), &(get_in(&1, ["runtime", "world"]) == "frog_pond"))

  defp all_text(recipe), do: recipe |> Jason.encode!() |> String.downcase()

  test "no frog_pond recipe says the channels always agree" do
    recipes = frog_pond_recipes()
    assert length(recipes) >= 5

    for r <- recipes, text = all_text(r) do
      refute text =~ "agree by construction",
             "#{r["slug"]} says the channels agree by construction"

      refute text =~ "always agree", "#{r["slug"]} says the channels always agree"
    end
  end

  test "every frog_pond recipe models the cue as reliable as the world makes it" do
    world_reliability = 1.0 - WorldPlane.Worlds.frog_pond().cue_noise

    for r <- frog_pond_recipes() do
      assert r["runtime"]["cue_reliability"] == world_reliability,
             "#{r["slug"]}: model cue reliability #{inspect(r["runtime"]["cue_reliability"])}, " <>
               "world #{world_reliability}"
    end
  end
end
