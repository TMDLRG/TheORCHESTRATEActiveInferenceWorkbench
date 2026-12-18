Code.require_file("../../support/l5_recompute_trace.exs", __DIR__)

defmodule WorkbenchWeb.L5.HarnessTest do
  @moduledoc """
  The L5 experiment's harness, debugged with scripted walkers only
  (`docs/decisions/l5-two-level-model.md`, section 4: "Before the freeze the harness is
  debugged only with scripted walkers and the single-decision and `corridor_turns` tests
  of section 3").

  The whole pipeline runs here at a tiny scale with walkers standing in for the agent.
  The agent runner itself is exercised on `corridor_turns` only, for three steps, and
  nothing about arrival is printed or asserted. No test here runs the two-level agent on
  `hierarchical_maze`, `forked_paths` or `deceptive_dead_end`.
  """
  use ExUnit.Case, async: false

  alias WorkbenchWeb.{L5Experiment, L5Result, L5Walkers}
  alias WorldModels.Spec.TwoLevelRelease

  @moduletag timeout: 600_000

  # The two-level tests need the release switch at :two_level; at :design_only they are
  # skipped (and reported as skipped), not silently passed.
  @two_level_only if TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp tmp(name) do
    dir = Path.join(System.tmp_dir!(), "l5-harness-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    Path.join(dir, name)
  end

  test "the plan at full scale is section 4's" do
    runs = L5Experiment.plan(:full)
    count = fn maze, arm -> Enum.count(runs, &(&1.maze == maze and &1.arm == arm)) end

    assert count.(:hierarchical_maze, :H) == 200
    assert count.(:hierarchical_maze, :F0) == 60
    assert count.(:hierarchical_maze, :R) == 60
    assert count.(:hierarchical_maze, :FL) == 100
    assert count.(:hierarchical_maze, :FL1) == 100

    for maze <- [:forked_paths, :deceptive_dead_end], arm <- [:H, :F0, :R] do
      assert count.(maze, arm) == 50
    end

    assert length(runs) == 820
    assert runs |> Enum.map(& &1.seed) |> Enum.min_max() == {2001, 2200}
    # Seeds are shared from 2001 up, so H, F0 and R can be compared run by run.
    assert %{maze: :hierarchical_maze, arm: :R, seed: 2060} in runs
    refute %{maze: :hierarchical_maze, arm: :R, seed: 2061} in runs
    assert L5Experiment.budget() == 60
  end

  test "the whole pipeline with scripted walkers: runs, checks, trace, recomputation, report" do
    runs = L5Experiment.plan(:tiny)
    counter = :counters.new(1, [])

    assert {:ok, results} =
             L5Experiment.execute(runs, L5Experiment.runner(:tiny, nil),
               workers: 4,
               progress: fn _done, _total -> :counters.add(counter, 1, 1) end
             )

    assert length(results) == length(runs)
    assert :counters.get(counter, 1) == length(runs)
    assert Enum.map(results, & &1.run) == runs

    trace = tmp("trace.jsonl")
    hash = L5Experiment.write_trace!(results, trace)
    assert byte_size(hash) == 64

    summary = L5Experiment.summarise(results)
    again = L5Recompute.recompute(trace)
    assert again["rows"] == results |> Enum.map(&length(&1.rows)) |> Enum.sum()

    for {{maze, arm}, s} <- summary do
      theirs = Map.fetch!(again["arms"], "#{maze}/#{arm}")
      assert theirs["runs"] == s.runs
      assert theirs["reached"] == s.reached
      assert theirs["upper_steps_counted"] == s.upper_steps_counted
      assert theirs["upper_steps_succeeded"] == s.upper_steps_succeeded
      assert theirs["moves_total"] == round(s.mean_moves_with_60s * s.runs)
      assert s.reached <= s.runs
      {low, high} = s.interval
      assert low <= s.share and s.share <= high
    end

    gates = L5Experiment.gates(summary)
    assert again["gates"] == %{"W1" => gates.w1, "W2" => gates.w2, "W3" => gates.w3}

    # Walkers give no verdict.
    report = L5Experiment.report(summary, :tiny)
    assert List.last(report) =~ "scripted walkers stood in for the agent"
    refute Enum.any?(report, &(&1 =~ "SENTENCE"))

    assert Enum.any?(
             report,
             &(&1 =~ "a random walker reaches the goal in about half the runs here")
           )

    # Every row has every column of section 4's trace.
    row = results |> hd() |> Map.fetch!(:rows) |> hd()

    for column <- ~w(maze arm seed step tile_before tile_after action blocked goal_bit hit_bit
                     region p_first current_region certainty upper_ran ticks_since upper_q_pi m
                     drawn terminal ms) do
      assert Map.has_key?(row, column), column
    end
  end

  test "a run is the same run when repeated (seeded walkers), and differs by seed" do
    run = %{maze: :corridor_turns, arm: :R, seed: 2001}
    assert L5Walkers.run(run).rows == L5Walkers.run(run).rows
    refute L5Walkers.run(run).rows == L5Walkers.run(%{run | seed: 2002}).rows
  end

  test "a raise, a failed T-certain and a failed T-sum each make the experiment invalid" do
    runs = for seed <- 2001..2006, do: %{maze: :corridor_turns, arm: :H, seed: seed}

    raising = fn run -> L5Walkers.run(run, raise_at: if(run.seed == 2003, do: 2)) end
    assert {:invalid, %{seed: 2003}, cause} = L5Experiment.execute(runs, raising, workers: 2)
    assert cause =~ "scripted failure at step 2"

    unsure = fn run ->
      L5Walkers.run(run, certainty: if(run.seed == 2002, do: 0.98, else: 1.0))
    end

    assert {:invalid, %{seed: 2002}, cause} = L5Experiment.execute(runs, unsure, workers: 2)
    assert cause =~ "T-certain failed"

    off = fn run ->
      result = L5Walkers.run(run)
      rows = Enum.map(result.rows, &Map.put(&1, "upper_belief_gap", 1.0e-9))
      if run.seed == 2005, do: %{result | rows: rows}, else: result
    end

    assert {:invalid, %{seed: 2005}, cause} = L5Experiment.execute(runs, off, workers: 2)
    assert cause =~ "T-sum failed"

    assert {:ok, _} = L5Experiment.execute(runs, &L5Walkers.run/1, workers: 2)
  end

  test "W1 to W3 are decided in whole numbers: exactly 0.30 passes" do
    arm = fn reached, runs -> %{reached: reached, runs: runs, share: reached / runs} end

    summary = fn h, f0, r ->
      %{
        {:hierarchical_maze, :H} => arm.(h, 200),
        {:hierarchical_maze, :F0} => arm.(f0, 60),
        {:hierarchical_maze, :R} => arm.(r, 60)
      }
    end

    assert L5Experiment.gates(summary.(180, 36, 36)) == %{w1: true, w2: true, w3: true}
    assert L5Experiment.gates(summary.(179, 0, 0)) == %{w1: false, w2: true, w3: true}
    # 0.90 - 37/60 = 0.2833.
    assert L5Experiment.gates(summary.(180, 37, 36)) == %{w1: true, w2: false, w3: true}
    assert L5Experiment.gates(summary.(200, 42, 43)) == %{w1: true, w2: true, w3: false}
  end

  test "one sentence for every result, by first match" do
    f = %{h: 0.975, f0: 0.1, r: 0.25, fl: 1.0, fl1: 0.85}

    assert L5Result.sentence(%{w1: false, w2: true, w3: true}, f) =~
             "below the 90% set beforehand"

    assert L5Result.sentence(%{w1: true, w2: false, w3: false}, f) =~
             "was not shown to raise that by the 30 points"

    assert L5Result.sentence(%{w1: true, w2: true, w3: false}, f) =~
             "a random next region did nearly as well (25%)"

    pass = L5Result.sentence(%{w1: true, w2: true, w3: true}, f)
    assert pass =~ "one agent whose model has two levels"

    assert pass =~
             "reached the goal in 97.5% of runs; without it, 10%; with a random next region, 25%."

    refute pass =~ ~r/significant|p-value|p =/

    assert L5Result.flat(f) =~
             "in 85% of runs at the same temperature (today's example, at temperature 2: 100%)."

    refute L5Result.flat(f) =~ "It reaches the goal too."
    assert L5Result.flat(%{f | fl1: 0.9}) =~ "It reaches the goal too."

    assert L5Result.invalid() ==
             "The test could not tell whether the upper level makes a difference."
  end

  test "the freeze receipt lists every frozen file, and a changed file is found" do
    root = L5Experiment.repo_root()

    for path <- L5Experiment.frozen_files(),
        do: assert(File.regular?(Path.join(root, path)), path)

    # The receipt asks git for the commit and the status: it needs a checkout.
    assert File.exists?(Path.join(root, ".git")), "the harness runs in a git checkout"

    for must <-
          ~w(l5-two-level-model.md hierarchical_plan.ex regions.ex two_level.ex region_obs_adapter.ex
                   plan.ex perceive.ex act.ex discrete_time.ex math.ex engine.ex observation_encoder.ex
                   worlds.ex spec_compiler.ex two_level_experiment_test.exs l5_recompute_trace.exs
                   active_inference_agent.ex prior.ex) do
      assert Enum.any?(L5Experiment.frozen_files(), &String.ends_with?(&1, "/" <> must)), must
    end

    a = L5Experiment.receipt(root)
    b = L5Experiment.receipt(root)
    assert L5Experiment.receipt_changes(a, b) == []
    assert L5Experiment.receipt_text(a) =~ "SHA-256 (carriage returns removed):"
    assert L5Experiment.receipt_text(a) =~ "base commit: " <> a.commit

    [path | _] = L5Experiment.frozen_files()
    edited = %{b | hashes: Map.put(b.hashes, path, "0")}
    assert L5Experiment.receipt_changes(a, edited) == ["changed: " <> path]

    assert L5Experiment.receipt_changes(a, %{b | commit: "x"}) == [
             "the base commit moved: #{a.commit} -> x"
           ]

    assert L5Experiment.receipt_changes(a, %{b | status: b.status <> "\n?? other.txt"}) == [
             "git status changed"
           ]

    assert L5Experiment.receipt_changes(a, %{b | status: b.status <> "\n?? out/trace.jsonl"}, [
             "out/"
           ]) == []
  end

  @tag skip: @two_level_only
  test "what the full scale starts each run with compiles on the experiment's mazes; no episode is started" do
    # A compile and nothing else: no agent is built, no decision is taken, no step.
    mazes = [:hierarchical_maze, :forked_paths, :deceptive_dead_end]
    prepared = L5Experiment.prepare(mazes)

    for maze <- mazes do
      context = prepared[maze]
      assert AgentPlane.BundleBuilder.TwoLevel.two_level?(context.two_level.bundle)
      refute AgentPlane.BundleBuilder.TwoLevel.two_level?(context.flat.bundle)
      assert context.flat.bundle.lookahead == 30
      assert :region in context.two_level.blanket.observation_channels
      refute :region in context.flat.blanket.observation_channels
      assert context.shipped == L5Experiment.shipped_digest(context.two_level.bundle)
    end

    # Arms H, F0 and R are started with the same options but for the planner's :message.
    opts = fn arm ->
      L5Experiment.episode_opts(%{maze: :hierarchical_maze, arm: arm, seed: 2001}, prepared)
    end

    h = opts.(:H)
    assert h[:max_steps] == 60
    assert h[:mode] == :pure
    assert h[:planner_mode] == :hierarchical
    assert h[:planner_params] == %{}
    assert h[:bundle].rng_seed == 2001

    for {arm, params} <- [F0: %{message: :uniform}, R: %{message: %{swap_seed: 2001}}] do
      other = opts.(arm)
      assert other[:planner_params] == params
      assert Keyword.delete(other, :planner_params) == Keyword.delete(h, :planner_params)
    end

    # The flat arms: today's example (look-ahead 30, the engine's default temperature),
    # and the same at temperature 1.
    fl = opts.(:FL)
    fl1 = opts.(:FL1)
    assert fl[:planner_mode] != :hierarchical
    assert fl[:bundle].lookahead == 30
    refute Map.has_key?(fl[:bundle], :softmax_temperature)
    assert fl1[:bundle].softmax_temperature == 1.0
    assert Map.delete(fl1[:bundle], :softmax_temperature) == fl[:bundle]
  end

  @tag skip: @two_level_only
  test "the agent runner on corridor_turns, three steps: rows for every arm, the arms tied together" do
    prepared = L5Experiment.prepare([:corridor_turns])

    runs =
      for arm <- [:H, :F0, :R, :FL, :FL1],
          seed <- [2001, 2002],
          do: %{maze: :corridor_turns, arm: arm, seed: seed}

    assert {:ok, results} =
             L5Experiment.execute(runs, &L5Experiment.run_agent(&1, prepared, max_steps: 3),
               workers: 2
             )

    assert :ok = L5Experiment.assert_arms_share!(results, prepared)
    by = Map.new(results, &{{&1.run.arm, &1.run.seed}, &1.rows})

    for {{arm, _seed}, rows} <- by do
      assert length(rows) == 3
      assert Enum.map(rows, & &1["step"]) == [1, 2, 3]
      for row <- rows, do: assert(is_binary(JSON.encode!(row)))
      first = hd(rows)
      assert_in_delta first["p_first"] |> Map.values() |> Enum.sum(), 1.0, 1.0e-9

      if arm in [:H, :F0, :R] do
        assert first["upper_ran"] == true
        assert first["certainty"] >= 0.99
        assert first["region"] == first["current_region"]
        assert_in_delta Enum.sum(first["m"]), 1.0, 1.0e-9
      else
        assert first["upper_ran"] == nil and first["m"] == nil and first["region"] == nil
      end
    end

    # F0's message is uniform; R's is H's with two entries swapped (or the same).
    for seed <- [2001, 2002] do
      [h, f0, r] = for arm <- [:H, :F0, :R], do: hd(by[{arm, seed}])
      assert f0["m"] == List.duplicate(1 / length(f0["m"]), length(f0["m"]))
      assert Enum.sort(r["m"]) == Enum.sort(h["m"])
      assert is_integer(r["drawn"])
      assert h["drawn"] == nil
    end

    # The flat arms differ in temperature only.
    a = L5Experiment.episode_opts(%{maze: :corridor_turns, arm: :FL, seed: 2001}, prepared)
    b = L5Experiment.episode_opts(%{maze: :corridor_turns, arm: :FL1, seed: 2001}, prepared)
    assert b[:bundle].softmax_temperature == 1.0
    refute Map.has_key?(a[:bundle], :softmax_temperature)
    assert a[:bundle].lookahead == 30
    assert Map.delete(b[:bundle], :softmax_temperature) == a[:bundle]
  end
end
