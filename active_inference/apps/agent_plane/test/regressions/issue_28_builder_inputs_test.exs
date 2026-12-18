defmodule AgentPlane.Regressions.Issue28BuilderInputsTest do
  @moduledoc """
  #28 §3/§6 and #29 §1: builder / action inputs that used to produce a silently
  wrong model or a late crash now fail early and clearly.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.SwapContext
  alias AgentPlane.BundleBuilder
  alias AgentPlane.Hierarchical
  alias ActiveInferenceCore.DiscreteTime, as: DT

  @moduletag issue: [28, 29]

  defp opts(over \\ []) do
    Keyword.merge(
      [
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: %{action_vocabulary: [:move_north, :move_south, :move_east, :move_west]},
        horizon: 1,
        policy_depth: 1
      ],
      over
    )
  end

  describe "for_maze/1 input checks (#28 §6)" do
    test "start_idx / goal_idx out of range" do
      assert_raise ArgumentError, ~r/start_idx must be in 0\.\.8, got 99/, fn ->
        BundleBuilder.for_maze(opts(start_idx: 99))
      end

      assert_raise ArgumentError, ~r/goal_idx must be in 0\.\.8, got 999/, fn ->
        BundleBuilder.for_maze(opts(goal_idx: 999))
      end

      assert_raise ArgumentError, ~r/start_idx/, fn ->
        BundleBuilder.for_maze(opts(start_idx: -1))
      end
    end

    test "empty action vocabulary" do
      assert_raise ArgumentError, ~r/action_vocabulary must not be empty/, fn ->
        BundleBuilder.for_maze(opts(blanket: %{action_vocabulary: []}))
      end
    end

    test "habit_prior must have one entry per policy" do
      # 4 actions, depth 1 => 4 policies
      assert_raise ArgumentError,
                   ~r/habit_prior must have one entry per policy \(4\), got 2/,
                   fn ->
                     BundleBuilder.for_maze(opts(habit_prior: [0.5, 0.5]))
                   end

      b = BundleBuilder.for_maze(opts(habit_prior: [0.25, 0.25, 0.25, 0.25]))
      assert b.e == [0.25, 0.25, 0.25, 0.25]
    end

    test "valid inputs still build" do
      assert %{dims: %{n_states: 9}} = BundleBuilder.for_maze(opts())
    end
  end

  describe "SwapContext (#28 §3)" do
    test "a wrong-length C is rejected, a right-length one is applied" do
      bundle = BundleBuilder.for_maze(opts())
      n = length(bundle.c)

      assert {:error, %Jido.Error.ValidationError{}} =
               SwapContext.run(%{c: [0.0, 1.0]}, %{state: %{bundle: bundle}})

      good = List.duplicate(-:math.log(n), n)

      # Applied as a write to `bundle.c` alone (not the whole bundle for Jido to merge).
      assert {:ok, %{}, [%Jido.Agent.StateOp.SetPath{path: [:bundle, :c], value: ^good}]} =
               SwapContext.run(%{c: good}, %{state: %{bundle: bundle}})
    end
  end

  describe "Hierarchical meta bundle (#29 §1)" do
    test "base horizon/depth 2/2 and 3/3 build a meta bundle that plans" do
      for h <- [2, 3] do
        ctx = %{a: List.duplicate(0.0, 640), b: List.duplicate(0.0, 640)}

        hier =
          Hierarchical.new(
            base_opts: opts(horizon: h, policy_depth: h),
            contexts: ctx,
            initial_context: :a
          )

        meta = hier.meta_bundle
        beliefs = DT.fresh_beliefs(meta)
        obs = List.replace_at(List.duplicate(0.0, length(meta.a)), 0, 1.0)

        # meta horizon is 2 with depth 1 for these base sizes: used to KeyError.
        assert %{action: action} = DT.choose_action(meta, beliefs, [obs], -1)
        refute is_nil(action)
      end
    end
  end
end
