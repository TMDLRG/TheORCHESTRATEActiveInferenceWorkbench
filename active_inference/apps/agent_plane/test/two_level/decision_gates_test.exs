Code.require_file("../support/two_level_helper.exs", __DIR__)

defmodule AgentPlane.TwoLevel.DecisionGatesTest do
  @moduledoc """
  The single-decision gates of `docs/decisions/l5-two-level-model.md`, section 3, run
  through `AgentPlane.Actions.HierarchicalPlan` from set beliefs: T-near, T-message,
  T-hop, the 2.17-nat bound, T-slots, T-clone (a), (b), (c), T-uniform, T-e, T-sum and
  T-certain.

  No test here takes more than one decision on `hierarchical_maze`, `forked_paths` or
  `deceptive_dead_end`, and on those three mazes only the gates section 3 names take a
  decision at all: T-near and T-hop (the lower level, from a set belief) and T-message,
  T-slots, the bound, T-sum and T-clone (c) (the upper level alone). T-clone (a) and (b),
  T-uniform and T-e run on the other mazes ("No preview of the experiment"). Each gate
  prints its measured value so it can be compared with the reviewers' separate version.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{HierarchicalPlan, Plan}
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.TwoLevelFixture, as: Fixture
  alias WorldPlane.Worlds

  # The mazes of the experiment: no lower-level decision is taken there except by the
  # gates section 3 names (T-near, T-hop).
  @experiment_mazes [:hierarchical_maze, :forked_paths, :deceptive_dead_end]

  defp other_mazes, do: Enum.reject(Fixture.mazes(), &(&1.id in @experiment_mazes))

  @moduletag timeout: 1_200_000
  # The refusals are logged by Jido as errors; they are what these tests ask for.
  @moduletag :capture_log

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  defp max_abs(xs, ys), do: Enum.zip_with(xs, ys, &abs(&1 - &2)) |> Enum.max()

  defp report(line), do: IO.puts("[l5 gate] " <> line)

  # ln(p_i / p_ref) for every plan with a non-zero probability.
  defp log_ratios(plans, posterior) do
    pairs = for {plan, p} <- Enum.zip(plans, posterior), p > 0.0, do: {plan, :math.log(p)}
    {_, ref} = hd(pairs)
    Map.new(pairs, fn {plan, lp} -> {plan, lp - ref} end)
  end

  describe "T-near" do
    test "next to the goal, the step onto it is no less likely than with the upper level off (less 0.01)" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        two_level = bundle.two_level
        agent = Fixture.agent(bundle, maze)
        t = 5

        diffs =
          for {tile, action} <- Fixture.onto_goal(maze) do
            own = Map.fetch!(two_level.region_of, tile)
            off = agent |> Fixture.at(tile, t) |> Fixture.decide!(%{message: :uniform})
            p_off = Fixture.first_actions(off)[action]

            # Arriving from each neighbouring region (and, as the held case, from the
            # tile's own), carrying the m held there, 0, 1 and 2 ticks after its update.
            for from <- [own | Map.fetch!(two_level.upper.neighbours, own)], ago <- 0..2 do
              held = Fixture.held(bundle, from, t - ago)
              on = agent |> Fixture.at(tile, t, held) |> Fixture.decide!()

              # A new region makes an upper step due; in the same region m is held.
              assert on.state.upper.ran? == (from != own), "#{maze.id}"
              assert on.state.upper.region == own

              p_on = Fixture.first_actions(on)[action]

              assert p_on >= p_off - 0.01,
                     "#{maze.id} tile #{tile} from region #{from}, #{ago} ticks: #{p_on} against #{p_off}"

              {p_on - p_off, p_on, p_off}
            end
          end
          |> List.flatten()

        {worst, p_on, p_off} = Enum.min_by(diffs, &elem(&1, 0))

        report(
          "T-near #{maze.id}: #{length(diffs)} cases, worst P(on) - P(off) = #{worst} " <>
            "(P(on) #{p_on}, P(off) #{p_off})"
        )
      end
    end
  end

  describe "T-message" do
    # {name, upper model, goal region} for the shipped mazes and for 50 seeded random
    # mazes (wall densities 0, 0.2, 0.3; sizes 3 to 12), the upper level alone.
    defp region_maps do
      shipped =
        for maze <- Fixture.mazes() do
          two_level = Fixture.bundle(maze).two_level
          {maze.id, two_level.upper, two_level.goal_region}
        end

      random =
        for maze <- Fixture.random_mazes(50) do
          regions = WorldPlane.Regions.partition(maze)
          goal = Map.fetch!(regions, maze.goal)
          {maze.id, TwoLevel.upper_model(WorldPlane.Regions.neighbours(regions), goal, 4.0), goal}
        end

      shipped ++ random
    end

    test "m is a distribution, and two or more hops from the goal region its mode is a neighbour on a shortest region path" do
      {cases, failures} =
        for {name, upper, goal_region} <- region_maps(), reduce: {0, []} do
          {cases, failures} ->
            r = map_size(upper.neighbours)
            distance = Fixture.region_distances(upper.neighbours, goal_region)

            for region <- 0..(r - 1), reduce: {cases, failures} do
              {cases, failures} ->
                m = TwoLevel.upper_step(upper, M.one_hot(r, region)).message
                assert length(m) == r
                assert Enum.all?(m, &(&1 >= 0.0))
                assert_in_delta Enum.sum(m), 1.0, 1.0e-12

                case Map.get(distance, region) do
                  d when is_integer(d) and d >= 2 ->
                    {mode, _} = TwoLevel.most_probable(m)

                    ok? =
                      mode in Map.fetch!(upper.neighbours, region) and
                        Map.fetch!(distance, mode) == d - 1 and mode != goal_region

                    {cases + 1, if(ok?, do: failures, else: [{name, region, mode} | failures])}

                  _ ->
                    {cases, failures}
                end
            end
        end

      report(
        "T-message: #{length(failures)} failures in #{cases} cases (#{length(region_maps())} region maps)"
      )

      assert failures == [], inspect(Enum.take(failures, 10))
      assert cases > 100
    end
  end

  describe "T-hop" do
    test "from the start, a message that names only the goal's region changes nothing: intermediate regions are needed" do
      maze = Worlds.hierarchical_maze()
      bundle = Fixture.bundle(maze)
      two_level = bundle.two_level
      start = Fixture.idx(maze, maze.start)
      agent = bundle |> Fixture.agent(maze) |> Fixture.at(start)

      # The region outcome the upper level would predict if it were sure of the goal's
      # region next: that column of the region likelihood.
      names_goal = Enum.map(two_level.upper.a, &Enum.at(&1, two_level.goal_region))
      distance = Fixture.region_distances(two_level.upper.neighbours, two_level.goal_region)
      assert Map.fetch!(distance, two_level.start_region) >= 5

      with_goal = Fixture.decide!(agent, %{message: names_goal}).state.policy_posterior
      off = Fixture.decide!(agent, %{message: :uniform}).state.policy_posterior
      diff = max_abs(with_goal, off)

      report("T-hop hierarchical_maze: max |posterior(goal-only m) - posterior(off)| = #{diff}")
      assert diff <= 1.0e-9

      # The upper level's own message does change it.
      on = Fixture.decide!(agent).state.policy_posterior
      assert max_abs(on, off) > 1.0e-3
    end
  end

  describe "the bound on the message" do
    test "ln m(any region) - ln m(current) is at most ln 9-ish (2.17 nats with 18 regions), however strong the goal preference" do
      for maze <- Fixture.mazes(), strength <- [4.0, 20.0] do
        two_level = Fixture.bundle(maze, preference_strength: strength).two_level
        r = two_level.n_regions

        if r > 1 do
          off = 0.05 / (r - 1)
          bound = :math.log((0.95 * 0.9 + off * 0.1) / (0.95 * 0.1 + off * 0.9))

          gaps =
            for region <- 0..(r - 1),
                m = TwoLevel.upper_step(two_level.upper, M.one_hot(r, region)).message,
                other <- 0..(r - 1),
                other != region do
              :math.log(Enum.at(m, other)) - :math.log(Enum.at(m, region))
            end

          largest = Enum.max(gaps)

          report(
            "bound #{maze.id} strength #{strength}: max ln m(next) - ln m(current) = #{largest} " <>
              "(bound for #{r} regions: #{bound})"
          )

          assert largest <= bound + 1.0e-12
          if maze.id == :hierarchical_maze, do: assert(bound < 2.1701 and largest <= 2.1701)
        end
      end
    end
  end

  describe "T-slots" do
    test "adding empty exit slots leaves m unchanged" do
      largest =
        for maze <- Fixture.mazes() do
          two_level = Fixture.bundle(maze).two_level
          upper = two_level.upper
          r = two_level.n_regions
          spare = TwoLevel.exit_actions() -- upper.actions
          stay = upper.b.stay

          padded = %{
            upper
            | actions: upper.actions ++ spare,
              policies: upper.policies ++ Enum.map(spare, &[&1]),
              b: Enum.reduce(spare, upper.b, &Map.put(&2, &1, stay))
          }

          assert length(padded.actions) == 9

          for region <- 0..(r - 1) do
            q = M.one_hot(r, region)
            a = TwoLevel.upper_step(upper, q)
            b = TwoLevel.upper_step(padded, q)
            # A slot no region has is not an option: E = 0, probability 0.
            assert Enum.drop(b.policy_posterior, length(upper.actions)) |> Enum.all?(&(&1 == 0.0))
            max_abs(a.message, b.message)
          end
          |> Enum.max()
        end
        |> Enum.max()

      report("T-slots: max |m - m with spare slots| = #{largest}")
      assert largest <= 1.0e-12
    end
  end

  describe "T-clone (a ship gate)" do
    test "(a) HierarchicalPlan with a set m is the stock Plan on a bundle whose C is bundle C + ln m" do
      for maze <- [Worlds.corridor_turns(), Worlds.frog_pond()] do
        bundle = Fixture.bundle(maze)
        r = bundle.two_level.n_regions
        tile = Fixture.idx(maze, maze.start)
        m = M.normalise(for region <- 1..r, do: region * 1.0)
        refute m == TwoLevel.uniform_message(r)

        agent = bundle |> Fixture.agent(maze) |> Fixture.at(tile)
        ours = Fixture.decide!(agent, %{message: m}).state.policy_posterior

        ln_m = Enum.map(m, &:math.log/1)

        c =
          bundle.c |> Enum.with_index() |> Enum.map(fn {x, o} -> x + Enum.at(ln_m, rem(o, r)) end)

        copy = %{bundle | c: c}
        stock = copy |> Fixture.agent(maze) |> Fixture.at(tile)
        {planned, []} = ActiveInferenceAgent.cmd(stock, Plan)
        diff = max_abs(ours, planned.state.policy_posterior)

        report("T-clone (a) #{maze.id}: max |posterior - stock Plan posterior| = #{diff}")
        assert diff <= 1.0e-12
      end
    end

    test "(b) a fifth lower action that copies :move_north leaves the ratios between the other plans unchanged" do
      for maze <- [Worlds.corridor_turns(), Worlds.frog_pond()] do
        bundle = Fixture.bundle(maze)
        tile = Fixture.idx(maze, maze.start)
        actions = bundle.actions ++ [:move_north_again]

        cloned = %{
          bundle
          | actions: actions,
            b: Map.put(bundle.b, :move_north_again, bundle.b.move_north),
            policies: BundleBuilder.enumerate_policies(actions, 3)
        }

        base = bundle |> Fixture.agent(maze) |> Fixture.at(tile) |> Fixture.decide!()
        with_clone = cloned |> Fixture.agent(maze) |> Fixture.at(tile) |> Fixture.decide!()
        assert length(with_clone.state.policy_posterior) == 125

        before = log_ratios(bundle.policies, base.state.policy_posterior)
        after_ = log_ratios(cloned.policies, with_clone.state.policy_posterior)
        ref = hd(bundle.policies)

        diff =
          for {plan, ratio} <- before do
            abs(ratio - (Map.fetch!(after_, plan) - Map.fetch!(after_, ref)))
          end
          |> Enum.max()

        report("T-clone (b) #{maze.id}: max change of a log ratio between the 64 plans = #{diff}")
        assert diff <= 1.0e-12
      end
    end

    test "(c) E_U is exactly uniform over :stay and the exits a region has, and a copied exit changes no ratio between the other plans" do
      largest =
        for maze <- Fixture.mazes(), reduce: 0.0 do
          largest ->
            two_level = Fixture.bundle(maze).two_level
            upper = two_level.upper
            r = two_level.n_regions

            for region <- 0..(r - 1), reduce: largest do
              largest ->
                q = M.one_hot(r, region)
                options = [:stay | Map.fetch!(upper.exits, region)]
                prior = TwoLevel.plan_prior(upper, q)

                for {[action], e} <- Enum.zip(upper.policies, prior) do
                  if action in options,
                    do: assert(e == 1.0 / length(options)),
                    else: assert(e == 0.0)
                end

                case Map.fetch!(upper.exits, region) do
                  [] ->
                    largest

                  [first | _] ->
                    # A copy of this region's first exit, for every region that has that exit.
                    copied = %{
                      upper
                      | actions: upper.actions ++ [:exit_copy],
                        policies: upper.policies ++ [[:exit_copy]],
                        b: Map.put(upper.b, :exit_copy, Map.fetch!(upper.b, first)),
                        exits:
                          Map.new(upper.exits, fn {s, exits} ->
                            {s, if(first in exits, do: exits ++ [:exit_copy], else: exits)}
                          end)
                    }

                    a = TwoLevel.upper_step(upper, q)
                    b = TwoLevel.upper_step(copied, q)
                    # The prior stays uniform over what the region has, the copy included.
                    assert TwoLevel.plan_prior(copied, q)
                           |> Enum.filter(&(&1 > 0.0))
                           |> Enum.uniq() ==
                             [1.0 / (length(options) + 1)]

                    before = log_ratios(upper.policies, a.policy_posterior)
                    after_ = log_ratios(copied.policies, b.policy_posterior)

                    diff =
                      for {plan, ratio} <- before do
                        abs(ratio - (Map.fetch!(after_, plan) - Map.fetch!(after_, [:stay])))
                      end
                      |> Enum.max()

                    max(largest, diff)
                end
            end
        end

      report("T-clone (c): max change of a log ratio between the upper plans = #{largest}")
      assert largest <= 1.0e-12
    end
  end

  describe "T-uniform and T-e" do
    test "T-uniform: with a uniform m the lower posterior is the one with no region preference" do
      for maze <- other_mazes() do
        bundle = Fixture.bundle(maze)
        agent = bundle |> Fixture.agent(maze) |> Fixture.at(Fixture.idx(maze, maze.start))
        uniform = Fixture.decide!(agent, %{message: :uniform}).state.policy_posterior
        {plain, []} = ActiveInferenceAgent.cmd(agent, Plan)
        diff = max_abs(uniform, plain.state.policy_posterior)

        report(
          "T-uniform #{maze.id}: max |posterior(uniform m) - posterior(no region preference)| = #{diff}"
        )

        assert diff <= 1.0e-12
      end
    end

    test "T-e: the whole bundle is bit-identical before and after HierarchicalPlan" do
      for maze <- other_mazes(),
          params <- [%{}, %{message: :uniform}, %{message: %{swap_seed: 7}}] do
        bundle = Fixture.bundle(maze)
        agent = bundle |> Fixture.agent(maze) |> Fixture.at(Fixture.idx(maze, maze.start))
        before = digest(agent.state.bundle)
        planned = Fixture.decide!(agent, params)

        assert planned.state.bundle == agent.state.bundle
        assert digest(planned.state.bundle) == before, "#{maze.id} #{inspect(params)}"
        for key <- [:a, :b, :c, :d], do: assert(planned.state.bundle[key] === bundle[key])
        # The message lives in the agent's :upper field.
        assert length(planned.state.upper.message) == bundle.two_level.n_regions
      end
    end
  end

  describe "T-sum and T-certain" do
    test "T-sum: the upper belief after its step is the tile belief summed by region, and its F is equal across plans" do
      for maze <- Fixture.mazes() do
        bundle = Fixture.bundle(maze)
        two_level = bundle.two_level
        agent = Fixture.agent(bundle, maze)

        for {tile, region} <- two_level.region_of do
          # 0.995 on the tile, the rest on some other tile: sure enough, not a point mass.
          other = two_level.region_of |> Map.keys() |> Enum.find(&(&1 != tile))
          believing = Fixture.believing(agent, %{tile => 0.995, other => 0.005})
          q = TwoLevel.region_belief(two_level, believing.state.marginal_state_belief)

          # The sum, done here by hand.
          by_hand =
            for s <- 0..(two_level.n_regions - 1) do
              Enum.sum(
                for {t, ^s} <- two_level.region_of,
                    do: Enum.at(believing.state.marginal_state_belief, t)
              )
            end

          assert max_abs(q, by_hand) <= 1.0e-12

          step = TwoLevel.upper_step(two_level.upper, q)
          assert max_abs(step.belief, q) <= 1.0e-12, "#{maze.id} region #{region}"
          assert Enum.max(step.f) - Enum.min(step.f) <= 1.0e-12
        end
      end
    end

    test "T-certain: a tile belief split between two regions is refused with a typed error, and nothing changes" do
      maze = Worlds.corridor_turns()
      bundle = Fixture.bundle(maze)
      two_level = bundle.two_level

      [a, b] =
        for region <- [0, 1],
            do:
              Enum.find(
                Map.keys(two_level.region_of) |> Enum.sort(),
                &(two_level.region_of[&1] == region)
              )

      agent = Fixture.agent(bundle, maze)

      for {split, certainty} <- [{%{a => 0.5, b => 0.5}, 0.5}, {%{a => 0.98, b => 0.02}, 0.98}],
          params <- [%{}, %{message: :uniform}, %{message: %{swap_seed: 1}}] do
        unsure = Fixture.believing(agent, split)

        # Straight from the action ...
        assert {:error, %Jido.Error.ValidationError{} = error} =
                 HierarchicalPlan.run(Map.put_new(params, :message, nil), %{state: unsure.state})

        assert error.message =~ "sure which region it is in"
        assert_in_delta error.details.certainty, certainty, 1.0e-12
        assert error.details.required == 0.99

        # ... and through cmd/2: an Error directive, the agent as it was.
        {same, [%Jido.Agent.Directive.Error{error: wrapped}]} =
          ActiveInferenceAgent.cmd(unsure, {HierarchicalPlan, params})

        # (The strategy records the failure under its own reserved key.)
        assert Map.delete(same.state, :__strategy__) == Map.delete(unsure.state, :__strategy__)
        assert AgentPlane.HaltOnError.explain(wrapped) =~ "sure which region it is in"
      end

      # 0.99 itself is enough.
      sure = Fixture.believing(agent, %{a => 0.99, b => 0.01})
      assert {:ok, planned} = Fixture.decide(sure)
      assert planned.state.upper.ran?
      assert_in_delta planned.state.upper.certainty, 0.99, 1.0e-12
    end

    test "a one-level bundle and a bad :message are refused with typed errors" do
      maze = Worlds.corridor_turns()
      bundle = Fixture.bundle(maze)
      agent = bundle |> Fixture.agent(maze) |> Fixture.at(Fixture.idx(maze, maze.start))

      for bad <- [[0.5, 0.5], [0.5, 0.6, 0.2], [1.5, -0.5, 0.0]] do
        assert {:error, error} = Fixture.decide(agent, %{message: bad})
        assert AgentPlane.HaltOnError.explain(error) =~ ":message"
      end

      # The parameter is typed: anything but nil, :uniform, a list of numbers or
      # %{swap_seed: integer} does not get as far as the action.
      for bad <- ["uniform", :off, %{swap_seed: "7"}, 3] do
        assert {:error, error} = Fixture.decide(agent, %{message: bad})
        assert is_exception(error), inspect(bad)
      end

      flat = %{agent | state: %{agent.state | bundle: Map.delete(bundle, :two_level)}}
      assert {:error, error} = Fixture.decide(flat)
      assert AgentPlane.HaltOnError.explain(error) =~ "two-level bundle"
    end
  end
end
