defmodule WorkbenchWeb.Regressions.IntegrationQa2RecipeClaimsTest do
  @moduledoc """
  The guide's example pages promised more than the examples do: L3 "solves" a maze in
  which it runs out of steps, L4 starts from "wrong" matrices (they are the maze's own),
  L5 runs two agents (Labs and Studio run one).

  Two recipes still said that the beam ranks plan prefixes by ambiguity; since #316 it
  ranks them by expected free energy. Two hierarchy recipes announced a context switch
  as the expected outcome of a run that has one flat agent and no second level.
  """
  use ExUnit.Case, async: true

  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}

  test "no recipe says that the beam prunes by ambiguity" do
    for r <- Loader.list(), do: assert(Loader.claim_errors(r) == [], r["slug"])

    for claim <- [
          "keep the w prefixes with the lowest single-step ambiguity",
          "keeping only a beam of the best prefixes by ambiguity"
        ] do
      assert [_] = Loader.claim_errors(%{"real" => claim})
    end
  end

  test "a hierarchy recipe that runs a flat agent says so where the run is announced" do
    for slug <- ["hierarchical-context-switch", "hierarchical-timescale-separation"] do
      recipe = Loader.get(slug)
      assert {:ok, _} = RecipeSpec.from_recipe(recipe)
      outcome = recipe["runtime"]["expected_outcome"]
      assert outcome =~ "only the base level", slug
      refute outcome =~ ~r/(agent changes direction|timescales decouple)/, slug
    end
  end

  test "the guide's examples name the size of their maze and promise only what they do" do
    catalogue = WorkbenchWeb.GuideLive.ExampleCatalog.all()
    assert length(catalogue) == 5

    for e <- catalogue do
      # By string, not String.to_existing_atom/1: the atom exists only once WorldPlane.Worlds
      # is loaded, so with some seeds this test ran first and raised.
      maze = Enum.find(WorldPlane.Worlds.all(), &(Atom.to_string(&1.id) == e.world))
      assert maze, "no world #{e.world}"
      assert e.world_note =~ "#{maze.width}×#{maze.height}", e.slug
      refute e.tagline <> e.world_note =~ ~r/solves|miscalibrated|wrong A/, e.slug
    end

    # L5: one agent with a two-level model, or, while that has not shipped
    # (`WorldModels.Spec.TwoLevelRelease`), the design that runs one flat agent.
    l5 = List.last(catalogue)

    if WorldModels.Spec.TwoLevelRelease.two_level?() do
      assert l5.name == "Two-level agent"
      assert l5.world_note =~ "The region map is given, not learned."
      refute l5.world_note =~ "run one flat agent"
    else
      assert l5.world_note =~ "run one flat agent"
    end
  end
end
