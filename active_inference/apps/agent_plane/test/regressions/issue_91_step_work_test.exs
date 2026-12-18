defmodule AgentPlane.Regressions.Issue91StepWorkTest do
  @moduledoc """
  #91 leftover: the planning guard bounded memory (policies, belief entries), not time.
  4 actions at depth 7 and horizon 10 on the 3x3 maze, a setting `/world` accepts, fits
  both caps (16,384 policies, 1.6M belief entries) and took 20 to 31 s per decision.

  `AgentPlane.BundleBuilder.check_step_work!/4` bounds the estimated work of one decision
  for the models a visitor sizes: the maze builder and the exhaustive sophisticated
  planner. Measurements and the choice of the bound are in
  `docs/decisions/audit-91-step-work-budget.md`. Nothing here asserts a wall-clock time.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.SophisticatedPlan
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.Meadow

  @moduletag issue: 91

  @four [:move_north, :move_south, :move_east, :move_west]

  # The state counts of the shipped mazes (`WorldPlane.Worlds.all/0`): 3x3, 5x3, 5x5,
  # 7x6 (two of them), the cue maze (5x5, two contexts) and 11x11.
  @maze_states [9, 15, 25, 42, 50, 121]

  # An open maze of the given size, as a page builds it.
  defp maze(width, height, depth, horizon, actions \\ @four) do
    BundleBuilder.for_maze(
      width: width,
      height: height,
      start_idx: 0,
      goal_idx: width * height - 1,
      walls: [],
      blanket: %{action_vocabulary: actions},
      horizon: horizon,
      policy_depth: depth
    )
  end

  defp fits?(depth, horizon, n_states, actions \\ @four) do
    BundleBuilder.check_step_work!(actions, depth, horizon, n_states) == :ok
  rescue
    ArgumentError -> false
  end

  describe "the maze builder" do
    test "refuses the 16,384-policy, horizon-10 setting and says what to lower" do
      # It fits both memory caps, which is why it used to be built.
      assert :ok = BundleBuilder.check_model_budget!(@four, 7, 10, 9)

      error = assert_raise ArgumentError, fn -> maze(3, 3, 7, 10) end
      message = Exception.message(error)

      assert message =~ "planning work for 16384 policies x horizon 10 on 9 states"
      assert message =~ "Lower policy_depth to 6 or less, or horizon to 3 or less"
    end

    test "builds what its refusal recommends, and not one step more" do
      assert length(maze(3, 3, 6, 10).policies) == 4096
      assert length(maze(3, 3, 7, 3).policies) == 16_384
      assert_raise ArgumentError, ~r/planning work/, fn -> maze(3, 3, 7, 4) end
    end

    test "builds the largest settings still allowed on the 11x11 maze, refuses the next" do
      # Depth 5 at horizon 5 is the L2 example: the heaviest model that ships.
      for {depth, horizon} <- [{3, 20}, {4, 10}, {5, 5}, {6, 2}] do
        bundle = maze(11, 11, depth, horizon)
        assert length(bundle.policies) == Integer.pow(4, depth)
        assert bundle.horizon == horizon
      end

      for {depth, horizon} <- [{4, 11}, {5, 6}, {6, 3}] do
        assert_raise ArgumentError, ~r/planning work/, fn -> maze(11, 11, depth, horizon) end
      end
    end

    test "the memory caps come first and say what they said" do
      assert_raise ArgumentError,
                   ~r/21807104 belief entries exceeds the maximum of 2000000/,
                   fn -> maze(11, 11, 7, 10) end

      assert_raise ArgumentError, ~r/policy space 4\^8 = 65536 exceeds/, fn ->
        maze(3, 3, 8, 8)
      end
    end

    test "fewer actions buy depth: the estimate counts policies, not depth" do
      assert length(maze(11, 11, 10, 8, [:move_north, :move_east]).policies) == 1024

      assert_raise ArgumentError, ~r/planning work for 1024 policies x horizon 9/, fn ->
        maze(11, 11, 10, 9, [:move_north, :move_east])
      end
    end
  end

  describe "what ships is inside the budget" do
    test "page defaults, the example specs and the cookbook's sizes, on every maze" do
      # {depth, horizon}: /world's default and L1, L4, L5 (3, 3); L3's model (4, 4); L2
      # (5, 5); the cookbook's longest plans on the 11x11 maze (3, 6).
      for n <- @maze_states, {depth, horizon} <- [{3, 3}, {4, 4}, {5, 5}, {3, 6}] do
        assert fits?(depth, horizon, n), "depth #{depth}, horizon #{horizon}, #{n} states"
      end

      # The cookbook runs depth 4 at horizon 6 on the 5x5 and 7x6 mazes, and its largest
      # model, depth 4 at horizon 10 on the 7x6 maze (sophisticated-plan-tree-search),
      # 0.32 of the budget.
      for n <- [25, 42], do: assert(fits?(4, 6, n))
      assert fits?(4, 10, 42)
      assert BundleBuilder.step_work(4, 4, 10, 42) == 3_233_968
    end

    test "the budget sits just above the heaviest shipped model (L2 on the 11x11 maze)" do
      heaviest = BundleBuilder.step_work(4, 5, 5, 121)
      assert heaviest == 9_771_397
      assert heaviest <= BundleBuilder.max_step_work()
      assert heaviest > 0.95 * BundleBuilder.max_step_work()
    end
  end

  describe "step_work/4" do
    test "counts each term of its formula" do
      # 4 actions, depth 2, horizon 3, 10 states: 16 policies, 16 * 4 * 10 belief
      # entries, 4 + 16 + 16 distinct predicted beliefs.
      assert BundleBuilder.step_work(4, 2, 3, 10) ==
               6 * 16 + div(16 * 16, 45) + 6 * 640 + 32 * 36 * 10

      # A plan deeper than the horizon shares every belief it has: 4 + 16 of them.
      assert BundleBuilder.step_work(4, 5, 2, 10) ==
               6 * 1024 + div(1024 * 1024, 45) + 6 * 1024 * 3 * 10 + 32 * 20 * 10
    end

    test "grows with every argument" do
      base = BundleBuilder.step_work(3, 3, 3, 20)
      assert BundleBuilder.step_work(4, 3, 3, 20) > base
      assert BundleBuilder.step_work(3, 4, 3, 20) > base
      assert BundleBuilder.step_work(3, 3, 4, 20) > base
      assert BundleBuilder.step_work(3, 3, 3, 21) > base
    end

    test "check_step_work!/4 validates depth and horizon like the memory guard" do
      assert_raise ArgumentError, ~r/policy_depth must be >= 1/, fn ->
        BundleBuilder.check_step_work!(@four, 0, 3, 9)
      end

      assert_raise ArgumentError, ~r/horizon must be >= 1/, fn ->
        BundleBuilder.check_step_work!(@four, 3, 0, 9)
      end

      # With nothing smaller to recommend, it says so.
      assert_raise ArgumentError, ~r/Use a smaller maze or fewer actions\.$/, fn ->
        BundleBuilder.check_step_work!(@four, 1, 1, 100_000)
      end
    end
  end

  describe "the exhaustive sophisticated planner" do
    defp plan(horizon, tree_policy) do
      bundle = maze(3, 3, 1, 1)

      state = %{
        bundle: bundle,
        beliefs: %{},
        obs_history: [],
        marginal_state_belief: bundle.d,
        last_action: nil,
        t: -1
      }

      SophisticatedPlan.run(
        %{horizon: horizon, tree_policy: tree_policy, beam_width: 8, discount: 0.95},
        %{state: state}
      )
    end

    test "refuses 4^7 policies at horizon 7, which fits the memory caps" do
      assert :ok = BundleBuilder.check_model_budget!(@four, 7, 7, 9)

      assert {:error, %Jido.Error.ValidationError{} = error} = plan(7, "exhaustive")
      assert Exception.message(error) =~ "planning work for 16384 policies x horizon 7"
    end

    test "still plans a horizon inside the budget, and a beam at any horizon it took before" do
      assert {:ok, %{last_policies: policies}} = plan(4, "exhaustive")
      assert length(policies) == 256

      assert {:ok, %{last_policies: kept}} = plan(7, "beam")
      assert length(kept) == 8
    end

    test "counts the step's Perceive over the model's own policies, as the beam does" do
      actions = [:move_north, :move_south, :move_east, :move_west]
      planning = BundleBuilder.step_work(4, 4, 4, 9)
      room = BundleBuilder.max_step_work() - planning

      # The same search fits alone and with a Perceive that leaves room, and is refused
      # when the Perceive takes the rest of the budget.
      assert :ok = BundleBuilder.check_step_work!(actions, 4, 4, 9)
      assert :ok = BundleBuilder.check_step_work!(actions, 4, 4, 9, room)

      assert_raise ArgumentError, ~r/plus the Perceive of the model's own policies/, fn ->
        BundleBuilder.check_step_work!(actions, 4, 4, 9, room + 1)
      end
    end
  end

  describe "models a page sizes, not a visitor" do
    test "the Bird Meadow builders keep the memory budget alone" do
      # 6 policies at horizon 3000 on 16 states: 288,096 belief entries, inside the
      # memory cap. The maze formula would put it over the step-work budget; the Meadow
      # builder does not ask it, as before.
      assert BundleBuilder.step_work(6, 1, 3000, 16) > BundleBuilder.max_step_work()

      bundle =
        Meadow.simple(width: 4, height: 4, preferred_token: :t1, policy_depth: 1, horizon: 3000)

      assert bundle.horizon == 3000
      assert length(bundle.policies) == 6
    end
  end
end
