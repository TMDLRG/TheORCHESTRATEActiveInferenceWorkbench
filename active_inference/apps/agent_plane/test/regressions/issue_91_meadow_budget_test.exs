defmodule AgentPlane.Regressions.Issue91MeadowBudgetTest do
  @moduledoc """
  #91 leftover: the maze builder and SophisticatedPlan bound the whole planning
  workload (`policies * (horizon + 1) * n_states` belief entries, at most 2 million),
  but the Meadow builders checked only the policy count and accepted 5.2M, 21.0M and
  14.4M (horizon 100000) entries. Every bundle builder now applies the same budget,
  before it builds A and B.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}

  @moduletag issue: 91

  # #14 cut the bird's actions from 9 to 6: depth 4 is now 6^4 x 5 x 160 = 1,036,800
  # entries and fits, so the refusal is shown at depth 5 (7,776 x 6 x 160 = 7,464,960).
  test "the earlier Complex model 4x4 at depth 5 (7.46M entries) is refused, quickly" do
    {us, result} =
      :timer.tc(fn ->
        assert_raise ArgumentError, ~r/belief entries exceeds the maximum/, fn ->
          Meadow.complex_position(width: 4, height: 4, preferred_token: :t1, policy_depth: 5)
        end
      end)

    assert %ArgumentError{} = result
    assert us < 2_000_000
  end

  test "Meadow simple 4x4 with horizon 100000 (9.6M entries) is refused" do
    assert_raise ArgumentError, ~r/belief entries/, fn ->
      Meadow.simple(width: 4, height: 4, preferred_token: :t1, policy_depth: 1, horizon: 100_000)
    end
  end

  test "ConvergentBird, Birdsong and the cue task apply the same budget" do
    assert_raise ArgumentError, ~r/belief entries/, fn ->
      Meadow.convergent(
        width: 8,
        height: 8,
        preferred_token: :t1,
        policy_depth: 1,
        horizon: 100_000
      )
    end

    assert_raise ArgumentError, ~r/belief entries/, fn ->
      Birdsong.build(policy_depth: 1, horizon: 1_000_000)
    end

    assert_raise ArgumentError, ~r/belief entries/, fn ->
      CueTask.build(policy_depth: 1, horizon: 1_000_000)
    end
  end

  test "the configurations the pages build still fit" do
    # Each tier at the size the page offers it: Complex on 8x8 only, Resonant on 4x4
    # only (its 8x8 model has 1344 states and is not built in the suite).
    for {tier, size, depth} <- [
          {:simple, 8, 1},
          {:convergent, 8, 1},
          {:complex, 8, 1},
          {:simple, 4, 1},
          {:convergent, 4, 1},
          {:resonant, 4, 2},
          {:complex_position, 8, 1},
          {:resonant_swap, 8, 1}
        ] do
      bundle =
        apply(Meadow, tier, [
          [width: size, height: size, preferred_token: :t1, policy_depth: depth]
        ])

      n = length(bundle.policies) * (bundle.horizon + 1) * bundle.dims.n_states

      assert :ok =
               BundleBuilder.check_model_budget!(
                 bundle.actions,
                 depth,
                 bundle.horizon,
                 bundle.dims.n_states
               )

      assert n <= 2_000_000
    end
  end
end
