defmodule AgentPlane.Regressions.Issue322Test do
  @moduledoc """
  #322: with a tile -> sector mapping that covered walls, sector subgoals could be wall
  tiles, and adjacency started from walls and wrapped around the row end, joining sectors
  that do not touch.

  The sector model those cases were written against (`AgentPlane.SectorModel`, the
  `:sectors` options of `AgentPlane.Hierarchical` and `select_sector/2`) is removed
  (`docs/decisions/l5-two-level-model.md`). Its adjacency cases live on against the region
  model that replaced it:

    * the row-wrap, wall and open-border cases in
      `test/two_level/builder_test.exs` ("ported from #322") and in
      `apps/world_plane/test/regions_test.exs`;
    * "a subgoal on a wall" has no successor: the two-level model has no subgoal tiles,
      and its builder refuses a start or goal that is not an open tile of a region
      (`test/two_level/builder_test.exs`).

  The check below is the part of #322 that never was about sectors.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [322]

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.Hierarchical
  alias SharedContracts.Blanket

  test "expected free energy rejects a preference vector of the wrong length" do
    a = [[0.9, 0.1], [0.1, 0.9]]
    chain = [[0.5, 0.5], [0.5, 0.5]]

    assert_raise ArgumentError, fn ->
      DiscreteTime.expected_free_energy(chain, a, [-1.0, -1.0, -1.0], 0)
    end
  end

  test "the removed sector options are refused by name, with the replacement" do
    base_opts = [
      width: 3,
      height: 1,
      start_idx: 0,
      goal_idx: 2,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1
    ]

    contexts = %{a: List.duplicate(0.0, 640)}

    for gone <- [sectors: %{0 => 0, 1 => 0, 2 => 1}, subgoals: %{0 => 0}] do
      assert_raise ArgumentError, ~r/no longer an option.*BundleBuilder\.TwoLevel/s, fn ->
        Hierarchical.new(
          [base_opts: base_opts, contexts: contexts, initial_context: :a] ++ [gone]
        )
      end
    end

    # Without them the context-switch library is as it was.
    h = Hierarchical.new(base_opts: base_opts, contexts: contexts, initial_context: :a)
    assert h.current_context == :a
    refute function_exported?(Hierarchical, :select_sector, 2)
    refute Code.ensure_loaded?(AgentPlane.SectorModel)
    refute function_exported?(WorldPlane.Worlds, :sectors_for, 1)
  end
end
