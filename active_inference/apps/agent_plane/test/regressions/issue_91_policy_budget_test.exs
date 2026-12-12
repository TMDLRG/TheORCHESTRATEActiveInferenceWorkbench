defmodule AgentPlane.Regressions.Issue91Test do
  @moduledoc """
  #90 / #91: the policy guard bounded only |A|^depth. It ignored horizon and
  n_states (a "legal" 10^5-policy / h=10 config still allocated ~0.5 GB), ran
  AFTER the B matrices were built, and SophisticatedPlan accepted any horizon.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.SophisticatedPlan
  alias AgentPlane.BundleBuilder

  @moduletag issue: [90, 91]

  @four [:move_north, :move_south, :move_east, :move_west]

  test "check_model_budget! rejects workloads whose belief tables are huge" do
    # 4^7 = 16,384 policies is under the policy cap but x 11 x 400 states is not.
    assert_raise ArgumentError, ~r/belief entries/, fn ->
      BundleBuilder.check_model_budget!(@four, 7, 10, 400)
    end

    assert :ok = BundleBuilder.check_model_budget!(@four, 3, 3, 9)
    assert :ok = BundleBuilder.check_model_budget!(@four, 7, 7, 9)
  end

  test "the policy cap is lowered (5^7 = 78,125 policies is refused)" do
    assert_raise ArgumentError, ~r/policy space/, fn ->
      BundleBuilder.check_policy_space!([:a, :b, :c, :d, :e], 7)
    end
  end

  test "for_maze checks the budget BEFORE building A/B (fails fast, no big allocation)" do
    big = for i <- 1..8, do: :"act_#{i}"

    {us, _} =
      :timer.tc(fn ->
        assert_raise ArgumentError, fn ->
          BundleBuilder.for_maze(
            width: 3,
            height: 3,
            start_idx: 0,
            goal_idx: 8,
            walls: [],
            blanket: %{action_vocabulary: big},
            horizon: 7,
            policy_depth: 7
          )
        end
      end)

    assert us < 500_000
  end

  test "SophisticatedPlan refuses an oversized horizon with a structured error" do
    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: %{action_vocabulary: @four},
        horizon: 1,
        policy_depth: 1
      )

    state = %{
      bundle: bundle,
      beliefs: %{},
      obs_history: [],
      marginal_state_belief: bundle.d,
      last_action: nil,
      t: -1
    }

    assert {:error, %Jido.Error.ValidationError{}} =
             SophisticatedPlan.run(
               %{horizon: 17, tree_policy: "exhaustive", beam_width: 8, discount: 0.95},
               %{state: state}
             )
  end

  test "measured threshold: the largest allowed 3x3 config (4^7 policies, horizon 7) stays within time/memory bounds" do
    # Measured on the dev box: ~1.5 s and ~5.0M heap words (~40 MB) for 1.18M belief
    # entries; the 2M-entry budget therefore costs at most ~3 s / ~70 MB. These bounds
    # are 4-5x looser than measured so CI noise does not flake them, but a regression to
    # the old ~0.5 GB / 48 s configuration would trip them.
    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: %{action_vocabulary: @four},
        horizon: 7,
        policy_depth: 7
      )

    {us, beliefs} = :timer.tc(fn -> ActiveInferenceCore.DiscreteTime.fresh_beliefs(bundle) end)
    assert us < 10_000_000
    assert :erts_debug.flat_size(beliefs) < 25_000_000
  end
end
