defmodule WorkbenchWeb.L5Experiment do
  @moduledoc """
  The harness of the L5 experiment, fixed before any multi-step run of the two-level
  agent (`docs/decisions/l5-two-level-model.md`, section 4).

  It is driven by `test/integration/l5/two_level_experiment_test.exs` (tagged
  `:slow_experiment`). This module holds what that test and the harness's own tests
  share: the plan of runs, the two runners (the agent through `WorkbenchWeb.Episode`,
  and the scripted walkers of `WorkbenchWeb.L5Walkers`), the per-run checks, the trace,
  the freeze receipt, the summary, the gates and the report.

  ## Rules it enforces

    * Runs are parallel over runs only; a run is sequential.
    * T-certain and T-sum are checked on every upper step of every run.
    * Any raise, and any failed check, aborts everything: the experiment is invalid, no
      verdict is given, and the cause is written beside the trace.
    * Nothing but progress (a count of finished runs) is printed before all runs finish.
    * Only the full scale gives a verdict. The smoke scale runs scripted walkers, which
      say nothing about the agent.
  """

  alias AgentPlane.BundleBuilder.TwoLevel
  alias WorkbenchWeb.{Episode, L5Result, L5Walkers, SpecCompiler}
  alias WorldModels.Seeds
  alias WorldPlane.Worlds

  @budget 60
  @main :hierarchical_maze
  @small [:forked_paths, :deceptive_dead_end]
  # The same multiple of the shortest path as 60 moves on the 11x11 maze (3.75 x 7 and 8).
  @scaled_budget %{forked_paths: 26, deceptive_dead_end: 30}
  @l5 "example-l5-hierarchical-composition"
  @two_level_arms [:H, :F0, :R]

  @doc "The move budget of a run (60)."
  @spec budget() :: pos_integer()
  def budget, do: @budget

  # -- The plan ---------------------------------------------------------------

  @doc """
  The runs of a scale, as `[%{maze, arm, seed}]`.

    * `:full` — section 4's: on `hierarchical_maze` arms H (seeds 2001 to 2200), F0 and R
      (2001 to 2060), FL and FL1 (2001 to 2100); on `forked_paths` and
      `deceptive_dead_end` arms H, F0 and R (2001 to 2050).
    * `:smoke` and `:tiny` — the same arms with fewer seeds, for scripted walkers.
  """
  @spec plan(:full | :smoke | :tiny) :: [map()]
  def plan(:full),
    do:
      runs(
        [H: 2001..2200, F0: 2001..2060, R: 2001..2060, FL: 2001..2100, FL1: 2001..2100],
        H: 2001..2050,
        F0: 2001..2050,
        R: 2001..2050
      )

  def plan(:smoke),
    do:
      runs(
        [H: 2001..2040, F0: 2001..2020, R: 2001..2020, FL: 2001..2010, FL1: 2001..2010],
        H: 2001..2008,
        F0: 2001..2008,
        R: 2001..2008
      )

  def plan(:tiny),
    do:
      runs(
        [H: 2001..2006, F0: 2001..2004, R: 2001..2004, FL: 2001..2003, FL1: 2001..2003],
        H: 2001..2002,
        F0: 2001..2002,
        R: 2001..2002
      )

  defp runs(main, small) do
    for({arm, seeds} <- main, seed <- seeds, do: %{maze: @main, arm: arm, seed: seed}) ++
      for maze <- @small, {arm, seeds} <- small, seed <- seeds do
        %{maze: maze, arm: arm, seed: seed}
      end
  end

  # -- Running ----------------------------------------------------------------

  @doc """
  Run every run of `runs` with `run_fun` (a function of one run), `opts[:workers]` at a
  time (default 13, at most the schedulers online), and check each (`check!/1`).

  `{:ok, results}` in the order of `runs`, or `{:invalid, run, cause}` at the first run
  that raised or failed a check; the runs still going are stopped. `opts[:progress]` is
  called with `(finished, total)` after each run and is the only output.
  """
  @spec execute([map()], (map() -> map()), keyword()) ::
          {:ok, [map()]} | {:invalid, map() | nil, String.t()}
  def execute(runs, run_fun, opts \\ []) do
    workers = opts |> Keyword.get(:workers, 13) |> min(System.schedulers_online()) |> max(1)
    progress = Keyword.get(opts, :progress, fn _done, _total -> :ok end)
    total = length(runs)

    outcome =
      runs
      |> Task.async_stream(&guarded(&1, run_fun),
        max_concurrency: workers,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.reduce_while({:ok, [], 0}, fn
        {:ok, {:ok, result}}, {:ok, done, n} ->
          progress.(n + 1, total)
          {:cont, {:ok, [result | done], n + 1}}

        {:ok, {:invalid, run, cause}}, _acc ->
          {:halt, {:invalid, run, cause}}

        {:exit, reason}, _acc ->
          {:halt, {:invalid, nil, "a run exited: " <> inspect(reason)}}
      end)

    case outcome do
      {:ok, done, _n} -> {:ok, Enum.reverse(done)}
      invalid -> invalid
    end
  end

  defp guarded(run, run_fun) do
    {:ok, check!(run_fun.(run))}
  rescue
    error -> {:invalid, run, Exception.format(:error, error, __STACKTRACE__)}
  catch
    kind, reason -> {:invalid, run, Exception.format(kind, reason, __STACKTRACE__)}
  end

  @doc """
  T-certain and T-sum on every upper step of a run's rows: the agent was at least 0.99
  sure of its region, the upper belief was the tile belief summed by region within
  1e-12, and the upper level's F was equal across plans within 1e-12. Returns the result
  or raises with the failing row.
  """
  @spec check!(map()) :: map()
  def check!(%{rows: rows} = result) do
    for %{"upper_ran" => true} = row <- rows do
      where = "#{row["maze"]} arm #{row["arm"]} seed #{row["seed"]} step #{row["step"]}"

      unless is_number(row["certainty"]) and row["certainty"] >= TwoLevel.certainty() do
        raise "T-certain failed at #{where}: Q(S) = #{inspect(row["certainty"])}"
      end

      unless is_number(row["upper_belief_gap"]) and row["upper_belief_gap"] <= 1.0e-12 and
               is_number(row["upper_f_spread"]) and row["upper_f_spread"] <= 1.0e-12 do
        raise "T-sum failed at #{where}: belief gap #{inspect(row["upper_belief_gap"])}, " <>
                "F spread #{inspect(row["upper_f_spread"])}"
      end
    end

    result
  end

  # -- The agent runner (full scale only) -------------------------------------

  @doc """
  Compile what the agent arms run in each of `maze_ids`: the L5 example spec (arms H, F0
  and R) and the same spec without its upper block (arms FL and FL1: today's flat
  example, `lookahead: 30`).

  Raises unless the example compiles to a two-level bundle, and unless that bundle is,
  by digest, what a second, separate compile of the example gives: the harness tests
  what ships.
  """
  @spec prepare([atom()]) :: map()
  def prepare(maze_ids) do
    spec = Seeds.Examples.fetch(@l5)
    flat_spec = without_upper(spec)

    Map.new(maze_ids, fn maze_id ->
      maze = Worlds.fetch(maze_id)
      {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, maze)
      {:ok, blanket} = SpecCompiler.agent_blanket(spec, maze)
      {:ok, flat_bundle, flat_opts} = SpecCompiler.compile(flat_spec, maze)
      {:ok, flat_blanket} = SpecCompiler.agent_blanket(flat_spec, maze)

      unless TwoLevel.two_level?(bundle) do
        raise "the L5 example does not compile to a two-level bundle " <>
                "(WorldModels.Spec.TwoLevelRelease.mode/0 is not :two_level?)"
      end

      if TwoLevel.two_level?(flat_bundle), do: raise("the flat arm's bundle has two levels")

      {:ok, again, again_opts} = SpecCompiler.compile(Seeds.Examples.fetch(@l5), maze)

      unless shipped_digest(bundle) == shipped_digest(again) and agent_opts == again_opts do
        raise "arm H's bundle on #{maze_id} is not the compiled L5 example"
      end

      {maze_id,
       %{
         maze: maze,
         shipped: shipped_digest(again),
         two_level: %{
           bundle: bundle,
           blanket: blanket,
           opts: SpecCompiler.episode_opts(agent_opts)
         },
         flat: %{
           bundle: flat_bundle,
           blanket: flat_blanket,
           opts: SpecCompiler.episode_opts(flat_opts)
         }
       }}
    end)
  end

  @doc "The spec without its upper block (`meta_agent`) and that block's wires."
  @spec without_upper(WorldModels.Spec.t()) :: WorldModels.Spec.t()
  def without_upper(spec) do
    upper = for %{type: "meta_agent", id: id} <- spec.topology.nodes, do: id

    topology = %{
      spec.topology
      | nodes: Enum.reject(spec.topology.nodes, &(&1.id in upper)),
        edges: Enum.reject(spec.topology.edges, &(&1.from_node in upper or &1.to_node in upper))
    }

    %{spec | topology: topology}
  end

  @doc """
  SHA-256 of a bundle as it ships: without the id a compile mints and with the seed a
  compile sets, so that the bundle of any run can be compared with the compiled example.
  """
  @spec shipped_digest(map()) :: String.t()
  def shipped_digest(bundle) do
    bundle |> Map.delete(:bundle_id) |> Map.put(:rng_seed, 0) |> digest()
  end

  @doc "SHA-256 (hex) of a term in deterministic external format."
  @spec digest(term()) :: String.t()
  def digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  @doc """
  What `WorkbenchWeb.Episode` is started with for a run, without the ids of the session
  and the agent. Arms H, F0 and R get the same options and differ only in the `:message`
  parameter of the planner; FL and FL1 get the flat bundle, FL1 at temperature 1.
  """
  @spec episode_opts(map(), map(), keyword()) :: keyword()
  def episode_opts(%{maze: maze_id, arm: arm, seed: seed}, prepared, opts \\ []) do
    %{maze: maze} = context = Map.fetch!(prepared, maze_id)
    built = if arm in @two_level_arms, do: context.two_level, else: context.flat

    bundle =
      built.bundle
      |> Map.put(:rng_seed, seed)
      |> then(&if(arm == :FL1, do: Map.put(&1, :softmax_temperature, 1.0), else: &1))

    [
      maze: maze,
      blanket: built.blanket,
      bundle: bundle,
      max_steps: Keyword.get(opts, :max_steps, @budget),
      goal_idx: SpecCompiler.goal_idx(maze),
      mode: :pure
    ] ++ Keyword.put(built.opts, :planner_params, planner_params(arm, seed))
  end

  # Arm R's draws have a stream of their own: the action seeds it apart from the planner.
  defp planner_params(:H, _seed), do: %{}
  defp planner_params(:F0, _seed), do: %{message: :uniform}
  defp planner_params(:R, seed), do: %{message: %{swap_seed: seed}}
  defp planner_params(_flat, _seed), do: %{}

  @doc """
  One run of the agent through `WorkbenchWeb.Episode` (pure mode, as Labs runs it):
  `%{run, rows, first_belief}`. Raises when a step fails, which makes the experiment
  invalid.
  """
  @spec run_agent(map(), map(), keyword()) :: map()
  def run_agent(%{maze: maze_id, arm: arm, seed: seed} = run, prepared, opts \\ []) do
    episode = episode_opts(run, prepared, opts)
    tag = "l5-#{maze_id}-#{arm}-#{seed}-#{System.unique_integer([:positive])}"
    {:ok, pid} = Episode.start_link([session_id: tag, agent_id: tag] ++ episode)

    try do
      timings = steps(pid, Keyword.fetch!(episode, :max_steps), [])
      summary = Episode.inspect_state(pid)
      bundle = Keyword.fetch!(episode, :bundle)

      rows =
        [summary.history, summary.world.history, timings]
        |> Enum.zip()
        |> Enum.with_index(1)
        |> Enum.map(fn {{entry, move, ms}, step} -> row(run, step, entry, move, ms, bundle) end)

      first = List.first(summary.history)
      %{run: run, rows: rows, first_belief: first && first.marginal_state_belief}
    after
      Episode.stop(pid)
    end
  end

  # Step until the world is terminal or the budget is spent; the time of each step in ms.
  defp steps(_pid, 0, timings), do: Enum.reverse(timings)

  defp steps(pid, left, timings) do
    started = System.monotonic_time(:microsecond)
    reply = Episode.step(pid)
    ms = (System.monotonic_time(:microsecond) - started) / 1000

    case reply do
      {:ok, _entry} ->
        steps(pid, left - 1, [ms | timings])

      {:done, %{history: history}} ->
        # A step that ended the run applied an action; a call that found the world
        # already terminal applied none.
        if length(history) > length(timings),
          do: Enum.reverse([ms | timings]),
          else: Enum.reverse(timings)

      {:error, reason} ->
        raise "a step failed: " <> inspect(reason, limit: 20, printable_limit: 600)
    end
  end

  defp row(run, step, entry, move, ms, bundle) do
    channels = entry.obs.channels
    upper = Map.get(entry, :upper)

    first =
      bundle.policies
      |> Enum.zip(entry.policy_posterior)
      |> Enum.reduce(%{}, fn {[action | _], p}, acc ->
        Map.update(acc, Atom.to_string(action), p, &(&1 + p))
      end)

    %{
      "maze" => Atom.to_string(run.maze),
      "arm" => Atom.to_string(run.arm),
      "seed" => run.seed,
      "step" => step,
      "tile_before" => Tuple.to_list(move.pos_before),
      "tile_after" => Tuple.to_list(move.pos_after),
      "action" => Atom.to_string(entry.action),
      "blocked" => move.pos_before == move.pos_after,
      "goal_bit" => Map.get(channels, :goal_cue) == :here or Map.get(channels, :tile) == :goal,
      "hit_bit" => Map.get(channels, :wall_hit) == :hit,
      "region" => Map.get(channels, :region),
      "p_first" => first,
      "current_region" => upper && upper.current_region,
      "certainty" => upper && upper.certainty,
      "upper_ran" => upper && upper.ran?,
      "ticks_since" => upper && upper.ticks_since,
      "upper_q_pi" => upper && upper.policy_posterior,
      "m" => upper && upper.message,
      "drawn" => if(upper && upper.ran?, do: upper.drawn),
      "upper_belief_gap" => upper && belief_gap(upper, entry.marginal_state_belief, bundle),
      "upper_f_spread" => upper && Enum.max(upper.f) - Enum.min(upper.f),
      "terminal" => entry.terminal?,
      "ms" => ms
    }
  end

  # T-sum, summed here by hand: the upper belief after its step against the tile belief
  # of this step summed by region.
  defp belief_gap(%{belief: belief}, tile_belief, %{
         two_level: %{region_of: region_of, n_regions: n}
       }) do
    sums =
      tile_belief
      |> Enum.with_index()
      |> Enum.reduce(List.duplicate(0.0, n), fn {p, tile}, acc ->
        case Map.fetch(region_of, tile) do
          {:ok, region} -> List.update_at(acc, region, &(&1 + p))
          :error -> acc
        end
      end)

    total = Enum.sum(sums)

    belief
    |> Enum.zip_with(sums, fn b, s -> abs(b - s / total) end)
    |> Enum.max()
  end

  @doc """
  The assertions that tie the arms together: for every seed that arms H, F0 and R share
  on a maze, their `WorkbenchWeb.Episode` options differ only in the planner's
  `:message` parameter, their bundle is the compiled L5 example by digest, and their
  first-tick tile belief is the same (within 1e-12, the tolerance of gate T-f). Raises
  otherwise.
  """
  @spec assert_arms_share!([map()], map()) :: :ok
  def assert_arms_share!(results, prepared) do
    by_key = Map.new(results, &{{&1.run.maze, &1.run.arm, &1.run.seed}, &1})

    for {{maze, :H, seed}, h} <- by_key, other <- [:F0, :R], x = by_key[{maze, other, seed}] do
      a = episode_opts(h.run, prepared)
      b = episode_opts(x.run, prepared)

      unless Keyword.delete(a, :planner_params) == Keyword.delete(b, :planner_params) do
        raise "arms H and #{other} differ in more than :message on #{maze}, seed #{seed}"
      end

      unless shipped_digest(Keyword.fetch!(a, :bundle)) == prepared[maze].shipped do
        raise "arm H's bundle on #{maze}, seed #{seed}, is not the compiled L5 example"
      end

      # The same belief within T-f's 1e-12: Plan reports the belief averaged over its plans,
      # so the last bits follow the plan posterior, which is what the arms differ in.
      unless same_belief?(h.first_belief, x.first_belief) do
        raise "arms H and #{other} start from different tile beliefs on #{maze}, seed #{seed}"
      end
    end

    :ok
  end

  defp same_belief?(a, b) when is_list(a) and is_list(b) and length(a) == length(b),
    do: a |> Enum.zip_with(b, &abs(&1 - &2)) |> Enum.max() <= 1.0e-12

  defp same_belief?(_a, _b), do: false

  # -- Trace ------------------------------------------------------------------

  @doc "Write the rows of all results, one JSON object per line. Returns the file's SHA-256."
  @spec write_trace!([map()], Path.t()) :: String.t()
  def write_trace!(results, path) do
    lines = for %{rows: rows} <- results, row <- rows, do: [JSON.encode!(row), "\n"]
    File.write!(path, lines)
    :sha256 |> :crypto.hash(File.read!(path)) |> Base.encode16()
  end

  # -- Summary and gates ------------------------------------------------------

  @doc """
  The figures of every (maze, arm), from the results: runs, how many reached the goal
  within the budget, the 95% Wilson interval of that share, the moves of the runs that
  reached (median and mean), the mean over all runs with the 60s counted in, how often
  an upper step reached the region its message named, and the mean time per move.
  """
  @spec summarise([map()]) :: %{{atom(), atom()} => map()}
  def summarise(results) do
    results
    |> Enum.group_by(&{&1.run.maze, &1.run.arm})
    |> Map.new(fn {{maze, _arm} = key, runs} ->
      outcomes = Enum.map(runs, &outcome(&1.rows, @budget))
      reached = for %{reached: true, moves: moves} <- outcomes, do: moves
      n = length(outcomes)
      {succeeded, counted} = upper_steps(runs)
      rows = Enum.flat_map(runs, & &1.rows)
      scaled = Map.get(@scaled_budget, maze)

      {key,
       %{
         runs: n,
         reached: length(reached),
         share: length(reached) / n,
         interval: wilson(length(reached), n),
         median_moves: median(reached),
         mean_moves: mean(reached),
         mean_moves_with_60s: mean(Enum.map(outcomes, & &1.moves)),
         reached_at_scaled_budget: scaled && Enum.count(runs, &outcome(&1.rows, scaled).reached),
         scaled_budget: scaled,
         upper_steps_counted: counted,
         upper_steps_succeeded: succeeded,
         blocked_moves: Enum.count(rows, & &1["blocked"]),
         moves: length(rows),
         reached_on_last_move: Enum.count(outcomes, &(&1.reached and &1.moves == @budget)),
         mean_ms_per_move: mean(Enum.map(rows, & &1["ms"]))
       }}
    end)
  end

  defp outcome(rows, budget) do
    within = Enum.take(rows, budget)
    last = List.last(within)
    reached = last != nil and last["terminal"] == true
    %{reached: reached, moves: if(reached, do: length(within), else: budget)}
  end

  # An upper step succeeded if, at the next upper step of the run, the most probable
  # region is the one its message named (largest entry, lowest id on ties). The last
  # upper step of a run is not counted.
  defp upper_steps(runs) do
    Enum.reduce(runs, {0, 0}, fn %{rows: rows}, acc ->
      steps = Enum.filter(rows, &(&1["upper_ran"] == true))

      steps
      |> Enum.zip(Enum.drop(steps, 1))
      |> Enum.reduce(acc, fn {step, next}, {succeeded, counted} ->
        {_p, named} = step["m"] |> Enum.with_index() |> Enum.max_by(fn {p, i} -> {p, -i} end)
        {succeeded + if(next["current_region"] == named, do: 1, else: 0), counted + 1}
      end)
    end)
  end

  @doc """
  W1, W2 and W3 from the summary, on `hierarchical_maze`, decided in whole numbers (so
  that exactly 0.30 passes): W1, H reaches the goal in at least 90% of its runs (180 of
  200); W2 and W3, H's share exceeds F0's and R's by at least 0.30.
  """
  @spec gates(map()) :: %{w1: boolean(), w2: boolean(), w3: boolean()}
  def gates(summary) do
    h = Map.fetch!(summary, {@main, :H})
    f0 = Map.fetch!(summary, {@main, :F0})
    r = Map.fetch!(summary, {@main, :R})

    %{
      w1: 10 * h.reached >= 9 * h.runs,
      w2: by_30_points?(h, f0),
      w3: by_30_points?(h, r)
    }
  end

  defp by_30_points?(a, b),
    do: 10 * (a.reached * b.runs - b.reached * a.runs) >= 3 * a.runs * b.runs

  @doc "The shares the sentences quote, from the summary."
  @spec figures(map()) :: L5Result.figures()
  def figures(summary) do
    share = fn arm -> Map.fetch!(summary, {@main, arm}).share end
    %{h: share.(:H), f0: share.(:F0), r: share.(:R), fl: share.(:FL), fl1: share.(:FL1)}
  end

  @doc """
  The report, as lines. At `:full` scale it ends with the gates and the sentence chosen
  by first match; at any other scale it says that scripted walkers ran and gives no
  verdict.
  """
  @spec report(map(), :full | :smoke | :tiny) :: [String.t()]
  def report(summary, scale) do
    arms =
      for {{maze, arm}, s} <- Enum.sort(summary) do
        {low, high} = s.interval

        base =
          "#{maze} #{arm}: reached #{s.reached} of #{s.runs} (#{L5Result.pct(s.share)}, 95% interval " <>
            "#{L5Result.pct(low)} to #{L5Result.pct(high)}); moves of the runs that reached: median " <>
            "#{fmt(s.median_moves)}, mean #{fmt(s.mean_moves)}; mean over all runs with the 60s counted in: " <>
            "#{fmt(s.mean_moves_with_60s)}; blocked moves #{s.blocked_moves} of #{s.moves}; reached on the " <>
            "60th move: #{s.reached_on_last_move}; mean time per move #{fmt(s.mean_ms_per_move)} ms"

        upper =
          if s.upper_steps_counted > 0 do
            "; upper steps that reached the region m named: #{s.upper_steps_succeeded} of " <>
              "#{s.upper_steps_counted} (#{L5Result.pct(s.upper_steps_succeeded / s.upper_steps_counted)}; " <>
              "the model assumes 90%)"
          else
            ""
          end

        scaled =
          if s.scaled_budget do
            "; within #{s.scaled_budget} moves (the same multiple of the shortest path): " <>
              "#{s.reached_at_scaled_budget} of #{s.runs}. At 60 moves a random walker reaches the goal " <>
              "in about half the runs here"
          else
            ""
          end

        base <> upper <> scaled
      end

    arms ++ verdict(summary, scale)
  end

  defp verdict(summary, :full) do
    gates = gates(summary)
    figures = figures(summary)
    h = Map.fetch!(summary, {@main, :H})

    [
      "H against the shortest path (16 moves): median #{fmt(h.median_moves)} moves when it reached",
      "W1 (H reaches the goal in at least 180 of 200 runs): #{pass(gates.w1)}",
      "W2 (share(H) - share(F0) >= 0.30): #{pass(gates.w2)}",
      "W3 (share(H) - share(R) >= 0.30): #{pass(gates.w3)}",
      "SENTENCE: " <> L5Result.sentence(gates, figures),
      "ALWAYS WITH: " <> L5Result.flat(figures)
    ]
  end

  defp verdict(_summary, scale) do
    [
      "SCALE #{scale}: scripted walkers stood in for the agent. These figures say nothing about " <>
        "the agent, and no verdict is given."
    ]
  end

  defp pass(true), do: "PASS"
  defp pass(false), do: "FAIL"

  defp fmt(nil), do: "none"
  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 2)
  defp fmt(x), do: to_string(x)

  defp mean([]), do: nil
  defp mean(xs), do: Enum.sum(xs) / length(xs)

  defp median([]), do: nil

  defp median(xs) do
    sorted = Enum.sort(xs)
    n = length(sorted)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, div(n, 2)) * 1.0,
      else: (Enum.at(sorted, div(n, 2) - 1) + Enum.at(sorted, div(n, 2))) / 2
  end

  @doc "The 95% Wilson score interval of `k` successes in `n` runs."
  @spec wilson(non_neg_integer(), pos_integer()) :: {float(), float()}
  def wilson(k, n) do
    z = 1.959963984540054
    p = k / n
    denominator = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / denominator
    half = z * :math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / denominator
    {max(centre - half, 0.0), min(centre + half, 1.0)}
  end

  # -- Freeze receipt ---------------------------------------------------------

  @frozen [
    "active_inference/docs/decisions/l5-two-level-model.md",
    "active_inference/apps/agent_plane/lib/agent_plane/actions/hierarchical_plan.ex",
    "active_inference/apps/world_plane/lib/world_plane/regions.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/bundle_builder/two_level.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/region_obs_adapter.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/actions/plan.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/actions/perceive.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/actions/act.ex",
    "active_inference/apps/active_inference_core/lib/active_inference_core/discrete_time.ex",
    "active_inference/apps/active_inference_core/lib/active_inference_core/math.ex",
    "active_inference/apps/world_plane/lib/world_plane/engine.ex",
    "active_inference/apps/world_plane/lib/world_plane/observation_encoder.ex",
    "active_inference/apps/world_plane/lib/world_plane/worlds.ex",
    "active_inference/apps/workbench_web/lib/workbench_web/spec_compiler.ex",
    "active_inference/apps/workbench_web/test/support/l5_experiment.ex",
    "active_inference/apps/workbench_web/test/support/l5_walkers.ex",
    "active_inference/apps/workbench_web/test/integration/l5/two_level_experiment_test.exs",
    "active_inference/apps/workbench_web/test/support/l5_recompute_trace.exs",
    # Beyond section 4's list: the agent, its prior, and what else a run loads.
    "active_inference/apps/agent_plane/lib/agent_plane/active_inference_agent.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/prior.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/bundle_builder.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/obs_adapter.ex",
    "active_inference/apps/agent_plane/lib/agent_plane/halt_on_error.ex",
    "active_inference/apps/workbench_web/lib/workbench_web/episode.ex",
    "active_inference/apps/workbench_web/lib/workbench_web/l5_result.ex",
    "active_inference/apps/world_plane/lib/world_plane/maze.ex",
    "active_inference/apps/shared_contracts/lib/shared_contracts/blanket.ex",
    "active_inference/apps/shared_contracts/lib/shared_contracts/observation_packet.ex",
    "active_inference/apps/world_models/lib/world_models/seeds/examples.ex",
    "active_inference/apps/world_models/lib/world_models/spec/two_level_release.ex",
    "active_inference/apps/world_models/lib/world_models/spec/topology.ex"
  ]

  @doc "The files whose content is frozen for the run, relative to the repository root."
  @spec frozen_files() :: [String.t()]
  def frozen_files, do: @frozen

  @doc """
  The freeze receipt: UTC time, base commit, `git status --porcelain`, and the SHA-256,
  carriage returns removed, of the packet and of every file the run loads.
  `%{time, commit, status, hashes: %{path => sha256}}`.
  """
  @spec receipt(Path.t()) :: map()
  def receipt(repo_root) do
    # Standard output only: a warning git writes to standard error must not end up in
    # the commit or the status and be read as a change.
    git = fn args ->
      case System.cmd("git", args, cd: repo_root) do
        {out, 0} -> String.trim_trailing(out)
        {out, code} -> raise "git #{Enum.join(args, " ")} failed (#{code}): #{out}"
      end
    end

    commit = git.(["rev-parse", "HEAD"])

    unless commit =~ ~r/\A[0-9a-f]{40}\z/ do
      raise "git rev-parse HEAD gave #{inspect(commit)}, not a commit id"
    end

    %{
      time: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      commit: commit,
      status: git.(["status", "--porcelain"]),
      hashes:
        Map.new(@frozen, fn path ->
          bytes = repo_root |> Path.join(path) |> File.read!() |> String.replace("\r", "")
          {path, :sha256 |> :crypto.hash(bytes) |> Base.encode16()}
        end)
    }
  end

  @doc "A receipt as text."
  @spec receipt_text(map()) :: String.t()
  def receipt_text(%{time: time, commit: commit, status: status, hashes: hashes}) do
    hash_lines = for {path, hash} <- Enum.sort(hashes), do: "#{hash}  #{path}"

    Enum.join(
      [
        "UTC time: #{time}",
        "base commit: #{commit}",
        "Elixir #{System.version()}, OTP #{System.otp_release()}, schedulers online #{System.schedulers_online()}",
        "git status --porcelain:",
        if(status == "", do: "(clean)", else: status),
        "SHA-256 (carriage returns removed):"
      ] ++ hash_lines,
      "\n"
    ) <> "\n"
  end

  @doc """
  What changed between two receipts: the frozen files whose hash differs, and whether
  the commit or the working tree's status moved. Status lines under `ignore` (the
  output directory, which the run itself fills) do not count. `[]` means nothing changed.
  """
  @spec receipt_changes(map(), map(), [String.t()]) :: [String.t()]
  def receipt_changes(before, later, ignore \\ []) do
    files = for {path, hash} <- before.hashes, later.hashes[path] != hash, do: "changed: #{path}"

    commit =
      if before.commit != later.commit,
        do: ["the base commit moved: #{before.commit} -> #{later.commit}"],
        else: []

    lines = fn status ->
      status
      |> String.split("\n", trim: true)
      |> Enum.reject(fn line -> Enum.any?(ignore, &String.contains?(line, &1)) end)
    end

    status =
      if lines.(before.status) != lines.(later.status),
        do: ["git status changed"],
        else: []

    files ++ commit ++ status
  end

  @doc "The repository root (the directory that holds `active_inference/`)."
  @spec repo_root() :: Path.t()
  def repo_root, do: Path.expand("../../../../..", __DIR__)

  @doc "The run function of a scale: the agent at `:full`, scripted walkers otherwise."
  @spec runner(atom(), map() | nil) :: (map() -> map())
  def runner(:full, prepared), do: &run_agent(&1, prepared)
  def runner(_scale, _prepared), do: &L5Walkers.run/1
end
