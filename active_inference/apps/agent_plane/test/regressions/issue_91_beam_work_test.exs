defmodule AgentPlane.Regressions.Issue91BeamWorkTest do
  @moduledoc """
  #91 leftover: `BundleBuilder.check_step_work!/4` bounded the maze builder and the
  exhaustive sophisticated planner; the beam branch of `SophisticatedPlan` kept only the
  memory cap on `beam_width` chains. The Builder allows a width of 64 at horizon 20, and on
  the 11x11 maze that decision is estimated at 4.8 times the budget the heaviest shipped
  model (the L2 example there) sits just under; measured, it took 3.6 times as long as
  that model's decision.

  `BundleBuilder.beam_work/4` prices a beam decision in the units of `step_work/4`; it
  grows with `beam_width * horizon`, not with all `|A|^horizon` policies.
  `check_beam_work!/5` holds it, plus the step's Perceive over the bundle's own policies,
  to the same budget. `docs/decisions/audit-91-step-work-budget.md` (section 8) has the
  measurements. Nothing here asserts a wall-clock time.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.SophisticatedPlan
  alias AgentPlane.BundleBuilder

  @moduletag issue: 91

  @four [:move_north, :move_south, :move_east, :move_west]
  @maze_states [9, 15, 25, 42, 50, 121]

  # An open maze of the given size, as a page builds it.
  defp maze(width, height, depth, horizon) do
    BundleBuilder.for_maze(
      width: width,
      height: height,
      start_idx: 0,
      goal_idx: width * height - 1,
      walls: [],
      blanket: %{action_vocabulary: @four},
      horizon: horizon,
      policy_depth: depth
    )
  end

  defp beam(width, horizon), do: %{tree_policy: "beam", beam_width: width, horizon: horizon}

  defp fits?(width, horizon, n_states, perceive \\ 0) do
    BundleBuilder.check_beam_work!(@four, width, horizon, n_states, perceive) == :ok
  rescue
    ArgumentError -> false
  end

  describe "beam_work/4" do
    test "counts each term of its formula" do
      # 4 actions, width 8, horizon 3, 10 states. Extended prefixes: 1*4 + 4*4 + 8*4 = 52.
      # Kept: 8 policies; their distinct predicted beliefs: 4 + 8 + 8 = 20.
      assert BundleBuilder.beam_work(4, 8, 3, 10) ==
               6 * 8 + div(8 * 8, 45) + 6 * 8 * 4 * 10 + 32 * 20 * 10 + 80 * 52 * 10

      # A beam wider than all policies keeps them all: 4^2 = 16 at horizon 2.
      assert BundleBuilder.beam_work(4, 64, 2, 10) ==
               6 * 16 + div(16 * 16, 45) + 6 * 16 * 3 * 10 + 32 * (4 + 16) * 10 +
                 80 * (4 + 16) * 10
    end

    test "grows with beam width times horizon, not with all policies" do
      # Past the first steps each step of horizon adds the same work: linear in horizon.
      steps = for h <- 10..20, do: BundleBuilder.beam_work(4, 8, h, 121)
      increments = steps |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)
      assert Enum.uniq(increments) |> length() == 1

      # The exhaustive search of that horizon would plan 4^20 policies.
      assert BundleBuilder.beam_work(4, 8, 20, 121) < BundleBuilder.max_step_work()
      assert BundleBuilder.step_work(4, 20, 20, 121) > 1_000_000 * BundleBuilder.max_step_work()

      # Doubling the width about doubles the work.
      ratio = BundleBuilder.beam_work(4, 64, 10, 121) / BundleBuilder.beam_work(4, 32, 10, 121)
      assert ratio > 1.8 and ratio < 2.2
    end
  end

  describe "the budget" do
    test "the Builder's largest beam on the 11x11 maze is refused and the message says what fits" do
      perceive = BundleBuilder.step_work(4, 1, 1, 121)

      error =
        assert_raise ArgumentError, fn ->
          BundleBuilder.check_beam_work!(@four, 64, 20, 121, perceive)
        end

      message = Exception.message(error)
      assert message =~ "planning work for a beam of width 64 over horizon 20 on 121 states"
      assert message =~ "is about 4.8 times what one decision may cost"
      assert message =~ "Lower beam_width to 12 or less, or horizon to 6 or less"

      assert fits?(12, 20, 121, perceive)
      refute fits?(13, 20, 121, perceive)
      assert fits?(64, 6, 121, perceive)
      refute fits?(64, 7, 121, perceive)
    end

    test "the largest horizon allowed at each width, per maze" do
      # {states, [largest horizon at width 8, 16, 32, 64]} with a one-step model.
      for {n, horizons} <- [
            {9, [20, 20, 20, 20]},
            {15, [20, 20, 20, 20]},
            {25, [20, 20, 20, 19]},
            {42, [20, 20, 20, 12]},
            {50, [20, 20, 19, 11]},
            {121, [20, 15, 9, 6]}
          ] do
        perceive = BundleBuilder.step_work(4, 1, 1, n)

        for {width, h} <- Enum.zip([8, 16, 32, 64], horizons) do
          assert fits?(width, h, n, perceive), "width #{width}, horizon #{h}, #{n} states"
          if h < 20, do: refute(fits?(width, h + 1, n, perceive))
        end
      end
    end

    test "what ships fits: the L3 example and the beam recipes, their Perceive included" do
      # L3: a depth-4, horizon-4 model and a beam of width 8 over horizon 10, on every maze.
      for n <- @maze_states do
        assert fits?(8, 10, n, BundleBuilder.step_work(4, 4, 4, n)), "L3 on #{n} states"
      end

      # The recipes run width 8 at their horizon: the largest is depth 4 at horizon 10 on
      # the 7x6 maze (sophisticated-plan-tree-search), and depth 3 at horizon 5 on the
      # 11x11 maze (sophisticated-plan-prune).
      assert fits?(8, 10, 42, BundleBuilder.step_work(4, 4, 10, 42))
      assert fits?(8, 5, 121, BundleBuilder.step_work(4, 3, 5, 121))
    end

    test "the Perceive is counted: the L2-sized model with a beam is over, with L3's it is not" do
      l2 = BundleBuilder.step_work(4, 5, 5, 121)
      assert l2 <= BundleBuilder.max_step_work()

      error =
        assert_raise ArgumentError, fn ->
          BundleBuilder.check_beam_work!(@four, 8, 10, 121, l2)
        end

      assert Exception.message(error) =~ "plus the Perceive of the model's own policies"
      assert fits?(8, 10, 121, BundleBuilder.step_work(4, 4, 4, 121))
    end

    test "with nothing smaller to recommend, it says so; width and horizon are validated" do
      assert_raise ArgumentError, ~r/Use a smaller model/, fn ->
        BundleBuilder.check_beam_work!(@four, 1, 1, 121, BundleBuilder.max_step_work())
      end

      assert_raise ArgumentError, ~r/beam_width must be >= 1/, fn ->
        BundleBuilder.check_beam_work!(@four, 0, 3, 9)
      end

      assert_raise ArgumentError, ~r/horizon must be >= 1/, fn ->
        BundleBuilder.check_beam_work!(@four, 8, 0, 9)
      end
    end
  end

  describe "SophisticatedPlan's beam branch" do
    test "refuses the Builder's largest beam on the 11x11 maze before any work" do
      bundle = maze(11, 11, 1, 1)

      assert {:error, %Jido.Error.ValidationError{} = error} =
               SophisticatedPlan.check_work(bundle, beam(64, 20))

      assert Exception.message(error) =~ "a beam of width 64 over horizon 20 on 121 states"

      state = %{
        bundle: bundle,
        beliefs: %{},
        obs_history: [],
        marginal_state_belief: bundle.d,
        last_action: nil,
        t: -1
      }

      assert {:error, %Jido.Error.ValidationError{}} =
               SophisticatedPlan.run(Map.put(beam(64, 20), :discount, 0.95), %{state: state})
    end

    test "accepts what the refusal recommends, and the beam settings that ship" do
      bundle = maze(11, 11, 1, 1)
      assert :ok = SophisticatedPlan.check_work(bundle, beam(12, 20))
      assert :ok = SophisticatedPlan.check_work(bundle, beam(64, 6))
      assert :ok = SophisticatedPlan.check_work(maze(11, 11, 4, 4), beam(8, 10))
    end

    test "counts the bundle's own model: an L2-sized model with L3's beam is refused" do
      assert {:error, %Jido.Error.ValidationError{} = error} =
               SophisticatedPlan.check_work(maze(11, 11, 5, 5), beam(8, 10))

      assert Exception.message(error) =~ "plus the Perceive of the model's own policies"
    end

    test "the memory cap still comes first and says what it said" do
      assert {:error, error} = SophisticatedPlan.check_work(maze(11, 11, 1, 1), beam(1_000, 20))
      assert Exception.message(error) =~ "belief entries exceeds the maximum of 2000000"
    end

    test "a beam at a horizon it always took still plans" do
      bundle = maze(3, 3, 1, 1)

      state = %{
        bundle: bundle,
        beliefs: %{},
        obs_history: [],
        marginal_state_belief: bundle.d,
        last_action: nil,
        t: -1
      }

      assert {:ok, %{last_policies: kept}} =
               SophisticatedPlan.run(Map.put(beam(8, 7), :discount, 0.95), %{state: state})

      assert length(kept) == 8
    end
  end
end
