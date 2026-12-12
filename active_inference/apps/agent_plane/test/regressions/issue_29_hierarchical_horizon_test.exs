defmodule AgentPlane.Regressions.Issue29HierarchicalHorizonTest do
  @moduledoc """
  #29 item 1 -- `Hierarchical.new/1` derived a meta bundle with horizon 2 and policy
  depth 1 for base horizons 2-3, which crashed planning (`horizon > policy_depth`,
  fixed by #5). The meta level must plan for every small base horizon.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [29]

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.{BundleBuilder, Hierarchical}
  alias SharedContracts.Blanket

  for {h, d} <- [{2, 2}, {3, 3}, {4, 4}] do
    test "base #{h}/#{d}: the meta bundle plans without crashing" do
      base_opts = [
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: Blanket.maze_default(),
        horizon: unquote(h),
        policy_depth: unquote(d)
      ]

      n_obs = BundleBuilder.for_maze(base_opts).dims.n_obs
      c = List.duplicate(0.0, n_obs)

      hier =
        Hierarchical.new(
          base_opts: base_opts,
          contexts: %{a: c, b: c},
          initial_context: :a
        )

      for bundle <- [hier.meta_bundle, hier.base_bundle] do
        result = DT.choose_action(bundle, DT.fresh_beliefs(bundle), [], 0)
        assert is_atom(result.action)
      end
    end
  end

  test "the moduledoc no longer promises a step/2 the module does not export" do
    refute function_exported?(Hierarchical, :step, 2)
    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(Hierarchical)
    refute doc =~ "`Hierarchical.step/2` is a"
  end
end
