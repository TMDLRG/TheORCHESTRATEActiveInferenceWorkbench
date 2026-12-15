defmodule WorkbenchWeb.Regressions.LearningAndBeamClaimsTest do
  @moduledoc """
  Two behaviours the recipes did not describe (measured, see the audit notes):

    * Learning A from the builder's own (already correct, but stochastic) likelihood with the
      default weak prior (pseudo-count 1) moves A by sampling noise, and corridor_turns runs
      got longer (5-9 steps without learning, 7-40 with). `dirichlet-learn-and-plan-simultaneously`
      missed the goal in 2 of 8 episodes, but so does the same agent with learning off (3 of 8):
      the flat goal-only preference leaves a depth-3 planner blind 7 steps from the goal.
    * The beam ranks plan prefixes by the expected free energy they have so far. A prefix that
      has not reached the goal observation earns no preference, so on forked_paths (goal 7 steps
      away) and deceptive_dead_end (8 steps) it drops the route long before it could score it.
  """
  use ExUnit.Case, async: true

  alias WorkbenchWeb.Cookbook.Loader

  defp text(slug) do
    r = Loader.get(slug)
    [r["runtime"]["expected_outcome"] | Map.values(r["audiences"])] |> Enum.join("\n")
  end

  test "learning recipes do not promise a goal, stability or a better plan" do
    plan = text("dirichlet-learn-and-plan-simultaneously")
    refute plan =~ ~r/still reaches the goal|is stable|plans better/
    assert plan =~ "Nothing here guarantees"
    assert plan =~ "without learning"

    a = text("dirichlet-learn-a-matrix")
    assert a =~ "more steps"
    assert a =~ "pseudo-count"
  end

  test "the deceptive-depth recipe does not promise that a deeper agent finds the goal" do
    kid = Loader.get("pomdp-deceptive-plan-depth")["audiences"]["kid"]
    refute kid =~ "finds the goal"
  end

  test "beam recipes on far-goal mazes say the goal is beyond the horizon" do
    for slug <- ["sophisticated-plan-tree-search", "sophisticated-plan-partial-observability"] do
      outcome = Loader.get(slug)["runtime"]["expected_outcome"]
      assert outcome =~ "8 steps from the start", slug
      assert outcome =~ "beyond", slug
    end

    assert Loader.get("sophisticated-plan-vs-naive")["runtime"]["expected_outcome"] =~
             "7 steps from the start"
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
