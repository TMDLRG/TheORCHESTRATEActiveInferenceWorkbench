defmodule AgentPlane.Regressions.Issue237Test do
  @moduledoc "#237: Hierarchical.switch_context installed a wrong-length C and EFE silently truncated."
  use ExUnit.Case, async: true

  alias AgentPlane.{BundleBuilder, Hierarchical}
  alias SharedContracts.Blanket

  @moduletag issue: [237]

  defp opts do
    [
      width: 3,
      height: 1,
      start_idx: 0,
      goal_idx: 2,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 2,
      policy_depth: 2
    ]
  end

  defp n_obs, do: BundleBuilder.for_maze(opts()).dims.n_obs

  defp hier(extra) do
    ok = List.duplicate(0.0, n_obs())

    Hierarchical.new(
      base_opts: opts(),
      contexts: Map.merge(%{neutral: ok}, extra),
      initial_context: :neutral
    )
  end

  test "a wrong-length context C is rejected at switch time (no silent truncation)" do
    h = hier(%{})
    h = %{h | contexts: Map.put(h.contexts, :short, [0.0, 1.0, 2.0])}
    assert_raise ArgumentError, ~r/n_obs/, fn -> Hierarchical.switch_context(h, :short) end
  end

  test "new/1 rejects a wrong-length or non-finite context up front" do
    ok = List.duplicate(0.0, n_obs())

    assert_raise ArgumentError, ~r/n_obs/, fn ->
      Hierarchical.new(
        base_opts: opts(),
        contexts: %{neutral: ok, bad: [1.0]},
        initial_context: :neutral
      )
    end

    assert_raise ArgumentError, ~r/finite/, fn ->
      Hierarchical.new(
        base_opts: opts(),
        contexts: %{neutral: ok, bad: List.replace_at(ok, 0, "x")},
        initial_context: :neutral
      )
    end
  end

  test "a valid switch still installs a normalised C of the right length" do
    ok = List.duplicate(0.0, n_obs())
    h = hier(%{explore: List.replace_at(ok, 0, 5.0)})
    h2 = Hierarchical.switch_context(h, :explore)
    assert length(h2.base_bundle.c) == n_obs()
  end
end
