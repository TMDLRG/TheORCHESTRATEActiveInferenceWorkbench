defmodule WorkbenchWeb.Regressions.LearningAndBeamClaimsTest do
  @moduledoc """
  What the planning and learning recipes promise rests on two settings: a goal further off
  than the horizon needs `lookahead` (or a horizon past it), and a belief that is said to
  sharpen has to start broad. The runs themselves are tested in `labs_reach_goal_test.exs`.
  """
  use ExUnit.Case, async: true

  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}

  defp runtime(slug), do: Loader.get(slug)["runtime"]

  # Recipes about something else than arriving: no pull to the goal, or another target.
  @not_about_the_goal ~w(epistemic-curiosity-driver preference-homeostatic-setpoint
                         preference-sculpt-trajectory)

  test "every recipe that plans can see its goal" do
    for %{"slug" => slug, "runtime" => rt} = r <- Loader.list(),
        RecipeSpec.runnable(r) == :ok,
        Enum.any?(["plan", "sophisticated_plan"], &(&1 in rt["actions_used"])),
        slug not in @not_about_the_goal do
      maze = WorldPlane.Worlds.all() |> Enum.find(&(to_string(&1.id) == rt["world"]))
      deep = if "sophisticated_plan" in rt["actions_used"], do: "horizon", else: "policy_depth"
      sees = rt[deep] + (rt["lookahead"] || 0)
      # perception-belief-over-history and bayes-sequential-urns plan 2 of 4 steps; they are
      # about the belief, and arrive.
      assert sees >= shortest(maze) or rt["world"] == "corridor_turns", "#{slug} sees #{sees}"
    end
  end

  test "recipes about a belief that sharpens start from a broad one" do
    for slug <- ~w(bayes-sequential-urns multimodal-sequential-fusion
                   epistemic-disambiguate-before-exploit epistemic-curiosity-driver
                   epistemic-uniform-prior-blind-spot) do
      assert runtime(slug)["d_prior"] == "uniform", slug
    end
  end

  test "no recipe promises a second route on a maze that has one" do
    for slug <- ~w(pomdp-forked-epistemic-win epistemic-info-gain-vs-reward) do
      text = Loader.get(slug) |> Map.drop(["math"]) |> inspect(limit: :infinity)
      refute text =~ ~r/shortcut|longer but more informative|info-rich/i, slug
    end
  end

  test "the waypoint and setpoint recipes set the preferences they talk about" do
    for slug <- ~w(preference-sculpt-trajectory preference-homeostatic-setpoint),
        do: assert([_ | _] = runtime(slug)["preferences"])
  end

  test "the stated distances are the mazes' shortest routes" do
    for {id, steps} <- [forked_paths: 7, deceptive_dead_end: 8] do
      m = WorldPlane.Worlds.fetch(id)
      assert shortest(m) == steps, to_string(id)
    end
  end

  defp shortest(m), do: bfs(m, [{m.start, 0}], MapSet.new([m.start]))

  defp bfs(_m, [], _seen), do: nil

  defp bfs(m, [{{c, r} = p, d} | rest], seen) do
    if p == m.goal do
      d
    else
      next =
        for {dc, dr} <- [{1, 0}, {-1, 0}, {0, 1}, {0, -1}],
            q = {c + dc, r + dr},
            Map.get(m.grid, q) not in [nil, :wall],
            not MapSet.member?(seen, q),
            do: q

      bfs(m, rest ++ Enum.map(next, &{&1, d + 1}), Enum.reduce(next, seen, &MapSet.put(&2, &1)))
    end
  end
end
