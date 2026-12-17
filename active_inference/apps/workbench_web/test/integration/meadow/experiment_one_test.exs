defmodule WorkbenchWeb.Meadow.ExperimentOneAnalysis do
  @moduledoc """
  The analysis of Experiment 1, fixed before the run: the sign-flip test, the
  bootstrap bound, the gates and the sentences the Bird Meadow page may use.
  See `docs/decisions/bird-meadow-approach.md`, section 3.
  """

  @seed 20_261_216
  @iterations 20_000
  @alpha 0.025

  def mean([]), do: 0.0
  def mean(xs), do: Enum.sum(xs) / length(xs)

  @doc "One-sided paired sign-flip p-value for mean(diffs) > 0."
  def sign_flip_p(diffs) do
    observed = mean(diffs)
    n = length(diffs)

    {hits, _rng} =
      Enum.reduce(1..@iterations, {0, rng()}, fn _, {hits, rng} ->
        {sum, rng} =
          Enum.reduce(diffs, {0.0, rng}, fn d, {sum, rng} ->
            {u, rng} = :rand.uniform_s(rng)
            {if(u < 0.5, do: sum - d, else: sum + d), rng}
          end)

        {if(sum / n >= observed - 1.0e-12, do: hits + 1, else: hits), rng}
      end)

    (1 + hits) / (1 + @iterations)
  end

  @doc "One-sided 95% upper bound of mean(diffs), percentile bootstrap."
  def upper_bound(diffs) do
    values = List.to_tuple(diffs)
    n = tuple_size(values)

    {means, _rng} =
      Enum.map_reduce(1..@iterations, rng(), fn _, rng ->
        {sum, rng} =
          Enum.reduce(1..n, {0.0, rng}, fn _, {sum, rng} ->
            {i, rng} = :rand.uniform_s(n, rng)
            {sum + elem(values, i - 1), rng}
          end)

        {sum / n, rng}
      end)

    means |> Enum.sort() |> Enum.at(ceil(0.95 * @iterations) - 1)
  end

  defp rng, do: :rand.seed_s(:exsss, {@seed, @seed, @seed})

  @doc "A gate on per-seed differences that are positive when the hypothesis holds."
  def gate(diffs) do
    p = sign_flip_p(diffs)
    m = mean(diffs)

    %{
      mean: m,
      p: p,
      pass: p < @alpha,
      large: p < @alpha and m >= 1.0,
      upper: upper_bound(diffs)
    }
  end

  @doc """
  The sentences the page may use. `valid` is the positive control: the scripted
  follower against the random walk.
  """
  def sentences(%{valid: %{large: false}}),
    do: ["The test could not tell whether birds with a shared song stay closer."]

  def sentences(%{g1: g1, g2: g2, g3: g3, g4: g4, p: p}) do
    supported? = g1.large and g2.large

    closeness =
      cond do
        supported? ->
          "With a shared song, birds stayed closer."

        g1.pass and g2.pass ->
          "With a shared song, birds stayed slightly closer."

        g2.pass ->
          "Birds stayed closer than random movers; sharing a song was not shown to be why."

        g1.pass ->
          "Shared-song birds stayed closer than different-song birds, " <>
            "but were not shown to beat random movers."

        true ->
          "A shared song was not shown to keep birds closer."
      end

    size =
      cond do
        supported? -> []
        g1.upper < 1.0 -> ["A shared song did not bring them a full tile closer."]
        true -> ["This test could not rule out a gain of a tile or more."]
      end

    direction =
      cond do
        g1.pass and g2.pass and g3.pass and g4.pass ->
          "Heading toward the song was part of why."

        g4.pass ->
          "They stepped toward their song more often than away."

        true ->
          "They were not shown to step toward it more often than away."
      end

    preference =
      cond do
        not g4.pass -> []
        p.pass -> ["Preferring the song added to that lean."]
        true -> ["The lean was not shown to need the preference."]
      end

    [closeness] ++ size ++ [direction] ++ preference
  end
end

defmodule WorkbenchWeb.Meadow.ExperimentOneTest do
  @moduledoc """
  EXPERIMENT 1 — do two birds that share a song stay closer?

  Design and result: `docs/decisions/bird-meadow-approach.md`, sections 3, 6
  and 7. The design was fixed before the runs; the assertions check the harness, never
  the hypothesis.

  Result (seeds 31 to 230 x 120 ticks, December 2026): with a shared song, birds
  stayed slightly closer. Mean distance 4.6 tiles with a shared song, 5.1 with
  different songs, 5.1 for random walks; every gate passed, no gain for the model
  reached one tile. A first run on seeds 1 to 30 measured about the same gaps, but
  neither passed.

  Correction: an earlier version of this test reported 5.27 tiles for the same
  song and 5.2 for different songs. Every bird then sang all four songs equally
  often whatever it preferred, so the two arms could not have differed and that
  comparison showed nothing.

  Scale: smoke (default) 2 seeds x 10 ticks; `MEADOW_EXPERIMENT_SCALE=quick`
  12 x 60; `full` 30 x 120; `confirm` 200 x 120 on seeds 31 to 230 (section 7).
  Only the last two print a verdict. `replay` runs seeds 1 and 2 for 120 ticks, to
  compare its trace with the first run's. The experiment is tagged
  `:slow_experiment`: run it with `--only slow_experiment`.
  `MEADOW_EXPERIMENT_WORKERS` limits how many runs go at once.

  `MEADOW_EXPERIMENT_MODEL=bearing` runs the harness with the old direction-only
  bird, to debug it without previewing the model under test.
  """

  use ExUnit.Case, async: false

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow}
  alias AgentPlane.Actions.{Act, Perceive, Plan}
  alias Jido.Agent.Directive
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorkbenchWeb.Meadow.ExperimentOneAnalysis, as: Analysis
  alias WorldPlane.Worlds.BirdMeadow

  @blanket Blanket.meadow_default()

  @arms [:same, :different, :random_direction, :no_preference, :random_walk, :follower]
  @scripted_arms [:random_walk, :follower]
  @moves [:move_north, :move_south, :move_east, :move_west]
  @scripted_actions [:stay | @moves] ++ [:sing_t1]
  @bearings [:north, :east, :south, :west]
  @size 8
  @start_distance 4

  describe "the analysis" do
    test "the sign-flip test separates a consistent gain from noise around zero" do
      assert Analysis.sign_flip_p(List.duplicate(1.0, 10)) < 0.005
      assert Analysis.sign_flip_p([1.0, -1.0, 2.0, -2.0, 0.5, -0.5]) > 0.3
      assert_in_delta Analysis.upper_bound(List.duplicate(0.4, 8)), 0.4, 1.0e-9
    end

    test "each pattern of gates gives the sentence fixed for it" do
      yes = %{pass: true, large: true, upper: 2.0}
      small = %{pass: true, large: false, upper: 0.8}
      no = %{pass: false, large: false, upper: 0.5}
      gates = %{valid: yes, g1: yes, g2: yes, g3: yes, g4: yes, p: yes}

      assert Analysis.sentences(gates) == [
               "With a shared song, birds stayed closer.",
               "Heading toward the song was part of why.",
               "Preferring the song added to that lean."
             ]

      assert ["With a shared song, birds stayed slightly closer." | _] =
               Analysis.sentences(%{gates | g1: small})

      assert [
               "A shared song was not shown to keep birds closer.",
               "A shared song did not bring them a full tile closer.",
               "They were not shown to step toward it more often than away."
             ] = Analysis.sentences(%{gates | g1: no, g2: no, g4: no})

      assert ["Birds stayed closer than random movers;" <> _ | _] =
               Analysis.sentences(%{gates | g1: no})

      assert [_only] = Analysis.sentences(%{gates | valid: no})
    end
  end

  @tag :slow_experiment
  @tag timeout: 43_200_000
  test "birds with a shared song, against different songs and the controls" do
    %{seeds: first_seed.._//1 = seeds, ticks: ticks, name: scale} = scale()
    n_seeds = Enum.count(seeds)
    model = System.get_env("MEADOW_EXPERIMENT_MODEL", "offset")
    started = System.monotonic_time(:second)

    bundles =
      Map.new([{:t1, 4.0}, {:t3, 4.0}, {:t1, 0.0}], fn {token, strength} = key ->
        {key, bundle(model, token, strength)}
      end)

    runs =
      for(arm <- @arms, seed <- seeds, do: {arm, seed})
      |> Task.async_stream(
        fn {arm, seed} -> run(arm, seed, ticks, bundles) end,
        timeout: :infinity,
        max_concurrency: workers()
      )
      |> Enum.map(fn {:ok, result} -> result end)

    # Harness integrity. Nothing here asserts the hypothesis.
    assert length(runs) == length(@arms) * n_seeds

    for r <- runs do
      assert r.start_distance == @start_distance
      assert length(r.rows) == 2 * ticks
      assert Enum.all?(r.rows, &(&1.distance in 1..14))
    end

    assert run(:random_walk, first_seed, ticks, bundles) ==
             Enum.find(runs, &(&1.arm == :random_walk and &1.seed == first_seed))

    report(runs, model, scale, n_seeds, ticks, System.monotonic_time(:second) - started)
  end

  # -- One run ------------------------------------------------------------------

  defp scale do
    case System.get_env("MEADOW_EXPERIMENT_SCALE") do
      "confirm" -> %{seeds: 31..230, ticks: 120, name: :confirm}
      "full" -> %{seeds: 1..30, ticks: 120, name: :full}
      "replay" -> %{seeds: 1..2, ticks: 120, name: :replay}
      "quick" -> %{seeds: 1..12, ticks: 60, name: :quick}
      _ -> %{seeds: 1..2, ticks: 10, name: :smoke}
    end
  end

  defp workers do
    case System.get_env("MEADOW_EXPERIMENT_WORKERS") do
      nil -> System.schedulers_online()
      n -> String.to_integer(n)
    end
  end

  defp bundle("offset", token, strength),
    do: Meadow.convergent_offset(opts(token, strength))

  defp bundle("bearing", token, strength),
    do: Meadow.convergent_bearing(opts(token, strength))

  defp opts(token, strength),
    do: [width: @size, height: @size, preferred_token: token, preference_strength: strength]

  defp stream(seed, role),
    do: :rand.seed_s(:exsss, {seed, :erlang.phash2(role), 20_261_216})

  # The same ordered pair of tiles, four apart, for every arm of a seed.
  defp start_pair(seed) do
    tiles = for r <- 0..(@size - 1), c <- 0..(@size - 1), do: {c, r}
    pairs = for a <- tiles, b <- tiles, manhattan(a, b) == @start_distance, do: {a, b}
    {i, _rng} = :rand.uniform_s(length(pairs), stream(seed, :start))
    Enum.at(pairs, i - 1)
  end

  defp run(arm, seed, ticks, bundles) do
    {pos_a, pos_b} = start_pair(seed)
    {:ok, meadow} = BirdMeadow.start_link(width: @size, height: @size, d_max: 5)
    :ok = BirdMeadow.add_bird(meadow, "alice", pos_a)
    :ok = BirdMeadow.add_bird(meadow, "bob", pos_b)

    birds = [
      new_bird("alice", :a, arm, seed, bundles),
      new_bird("bob", :b, arm, seed, bundles)
    ]

    {rows, _birds} =
      Enum.map_reduce(1..ticks, birds, fn t, birds ->
        decided = Enum.map(birds, &decide(&1, t, meadow))

        actions =
          Map.new(decided, fn {bird, row} ->
            {bird.id,
             ActionPacket.new(%{t: 0, action: row.action, agent_id: bird.id, blanket: @blanket})}
          end)

        {:ok, _} = BirdMeadow.multi_step(meadow, actions)
        positions = BirdMeadow.peek(meadow).positions
        distance = manhattan(positions["alice"], positions["bob"])

        tick_rows =
          for {bird, row} <- decided,
              do: Map.merge(row, %{tick: t, position: positions[bird.id], distance: distance})

        {tick_rows, Enum.map(decided, &elem(&1, 0))}
      end)

    GenServer.stop(meadow)

    %{
      arm: arm,
      seed: seed,
      start_distance: manhattan(pos_a, pos_b),
      rows: List.flatten(rows)
    }
  end

  defp new_bird(id, role, arm, seed, bundles) do
    token = if arm == :different and role == :b, do: :t3, else: :t1
    strength = if arm == :no_preference, do: 0.0, else: 4.0

    agent =
      unless arm in @scripted_arms do
        rng_seed = if role == :a, do: seed, else: seed + 10_000
        bundle = Map.put(Map.fetch!(bundles, {token, strength}), :rng_seed, rng_seed)
        ActiveInferenceAgent.fresh(id, bundle, @blanket)
      end

    %{id: id, arm: arm, token: token, agent: agent, rng: stream(seed, {:bird, role})}
  end

  defp decide(bird, t, meadow) do
    {:ok, obs} = BirdMeadow.observe(meadow, bird.id)
    heard = obs.channels

    {supplied, rng} =
      if bird.arm == :random_direction and heard.hearing_amp != :silence do
        {i, rng} = :rand.uniform_s(4, bird.rng)
        {Enum.at(@bearings, i - 1), rng}
      else
        {heard.hearing_bearing, bird.rng}
      end

    obs = %{obs | channels: %{heard | hearing_bearing: supplied}}
    {bird, choice} = choose(%{bird | rng: rng}, t, obs)

    row =
      Map.merge(choice, %{
        bird: bird.id,
        token: bird.token,
        heard_token: heard.hearing_token,
        heard_amp: heard.hearing_amp,
        true_bearing: heard.hearing_bearing,
        supplied_bearing: supplied
      })

    {bird, row}
  end

  defp choose(%{agent: nil} = bird, _t, obs) do
    heard = obs.channels

    {action, rng} =
      if bird.arm == :follower and heard.hearing_token == bird.token do
        {:"move_#{heard.hearing_bearing}", bird.rng}
      else
        {i, rng} = :rand.uniform_s(length(@scripted_actions), bird.rng)
        {Enum.at(@scripted_actions, i - 1), rng}
      end

    {%{bird | rng: rng}, %{action: action, probabilities: %{}, belief: nil}}
  end

  defp choose(bird, t, obs) do
    {a1, _} = ActiveInferenceAgent.cmd(bird.agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
    {a3, directives} = ActiveInferenceAgent.cmd(a2, Act)

    action =
      case Enum.find(directives || [], &match?(%Directive.Emit{}, &1)) do
        %Directive.Emit{signal: %{data: %{action: action}}} -> action
        _ -> a3.state.last_action
      end

    probabilities =
      a3.state.bundle.policies
      |> Enum.zip(a3.state.policy_posterior)
      |> Enum.reduce(%{}, fn {[first | _], p}, acc -> Map.update(acc, first, p, &(&1 + p)) end)

    belief = if t in [1, 60, 120], do: distance_belief(a3.state)

    {%{bird | agent: a3}, %{action: action, probabilities: probabilities, belief: belief}}
  end

  # P(partner is d tiles away), for d = 1..14. Only the offset model has a distance.
  defp distance_belief(%{bundle: %{dims: %{offsets: offsets}}} = state) do
    by_distance =
      offsets
      |> Enum.zip(state.marginal_state_belief)
      |> Enum.reduce(%{}, fn {{dx, dy}, p}, acc ->
        Map.update(acc, abs(dx) + abs(dy), p, &(&1 + p))
      end)

    Enum.map(1..14, &Map.get(by_distance, &1, 0.0))
  end

  defp distance_belief(_state), do: nil

  # -- Measures -----------------------------------------------------------------

  defp own_song?(row, amps), do: row.heard_token == row.token and row.heard_amp in amps

  defp category(%{action: action, true_bearing: bearing}) do
    cond do
      action == :"move_#{bearing}" -> :toward
      action == :"move_#{opposite(bearing)}" -> :away
      action in @moves -> :sideways
      true -> :hold
    end
  end

  defp opposite(:north), do: :south
  defp opposite(:south), do: :north
  defp opposite(:east), do: :west
  defp opposite(:west), do: :east

  defp measures(%{rows: rows}) do
    distances = rows |> Enum.filter(&(&1.bird == "alice")) |> Enum.map(& &1.distance)
    ticks = length(distances)
    events = Enum.filter(rows, &own_song?(&1, [:soft, :medium]))
    counts = Enum.frequencies_by(events, &category/1)

    m2 =
      if events == [],
        do: 0.0,
        else: (Map.get(counts, :toward, 0) - Map.get(counts, :away, 0)) / length(events)

    %{
      m1: Analysis.mean(distances),
      m1_late: distances |> Enum.drop(div(2 * ticks, 3)) |> Analysis.mean(),
      final: List.last(distances) * 1.0,
      within_2: Enum.count(distances, &(&1 <= 2)) / ticks,
      m2: m2,
      heard: Enum.count(rows, &own_song?(&1, [:soft, :medium, :loud])) / length(rows),
      events: length(events),
      counts: counts
    }
  end

  # -- Report -------------------------------------------------------------------

  defp report(runs, model, scale, n_seeds, ticks, seconds) do
    by_arm =
      Map.new(@arms, fn arm ->
        {arm,
         runs |> Enum.filter(&(&1.arm == arm)) |> Enum.sort_by(& &1.seed) |> Enum.map(&measures/1)}
      end)

    column = fn arm, key -> Enum.map(by_arm[arm], &Map.fetch!(&1, key)) end
    avg = fn arm, key -> Analysis.mean(column.(arm, key)) end
    round3 = &Float.round(&1 * 1.0, 3)

    IO.puts(
      "\nExperiment 1 — model #{model}, #{scale}: #{n_seeds} seeds x #{ticks} ticks, " <>
        "#{length(@arms)} arms, start distance #{@start_distance}, #{seconds}s"
    )

    for arm <- @arms do
      events = Enum.sum(column.(arm, :events))

      shares =
        Enum.map_join([:toward, :hold, :sideways, :away], " ", fn c ->
          n = by_arm[arm] |> Enum.map(&Map.get(&1.counts, c, 0)) |> Enum.sum()
          "#{c}=#{if events > 0, do: round3.(n / events), else: "-"}"
        end)

      IO.puts(
        "  #{arm}: M1=#{round3.(avg.(arm, :m1))} late=#{round3.(avg.(arm, :m1_late))} " <>
          "final=#{round3.(avg.(arm, :final))} within2=#{round3.(avg.(arm, :within_2))} " <>
          "M2=#{round3.(avg.(arm, :m2))} heard=#{round3.(avg.(arm, :heard))} " <>
          "events=#{events} #{shares}"
      )
    end

    for arm <- @arms do
      IO.puts(
        "  per-seed M1 #{arm}: #{inspect(Enum.map(column.(arm, :m1), round3), limit: :infinity)}"
      )

      IO.puts(
        "  per-seed M2 #{arm}: #{inspect(Enum.map(column.(arm, :m2), round3), limit: :infinity)}"
      )
    end

    path =
      System.get_env("MEADOW_EXPERIMENT_TRACE") ||
        Path.join(System.tmp_dir!(), "meadow_experiment_trace.csv")

    trace = trace_csv(runs)
    File.write!(path, trace)
    hash = :sha256 |> :crypto.hash(trace) |> Base.encode16(case: :lower)
    IO.puts("  trace: #{path}\n  trace sha256: #{hash}")

    if scale in [:full, :confirm] and model == "offset" do
      minus = fn a, b, key -> Enum.zip_with(column.(a, key), column.(b, key), &(&1 - &2)) end

      gates = %{
        valid: Analysis.gate(minus.(:random_walk, :follower, :m1)),
        g1: Analysis.gate(minus.(:different, :same, :m1)),
        g2: Analysis.gate(minus.(:random_walk, :same, :m1)),
        g3: Analysis.gate(minus.(:random_direction, :same, :m1)),
        g4: Analysis.gate(column.(:same, :m2)),
        p: Analysis.gate(minus.(:same, :no_preference, :m2))
      }

      for name <- [:valid, :g1, :g2, :g3, :g4, :p] do
        g = gates[name]

        IO.puts(
          "  gate #{name}: mean=#{round3.(g.mean)} p=#{Float.round(g.p, 5)} " <>
            "pass=#{g.pass} large=#{g.large} upper95=#{round3.(g.upper)}"
        )
      end

      IO.puts("\n  PAGE SENTENCES: " <> Enum.join(Analysis.sentences(gates), " "))
    else
      IO.puts("  (no verdict: only full or confirm scale with the offset model gives one)")
    end
  end

  defp trace_csv(runs) do
    header =
      "arm,seed,tick,bird,col,row,distance,action,heard_token,heard_amp,true_bearing," <>
        "supplied_bearing,probabilities,distance_belief\n"

    lines =
      for r <- runs, row <- r.rows do
        {col, line_row} = row.position

        probs =
          row.probabilities |> Enum.sort() |> Enum.map_join(";", fn {a, p} -> "#{a}:#{p}" end)

        belief = if row.belief, do: Enum.join(row.belief, ";"), else: ""

        Enum.join(
          [r.arm, r.seed, row.tick, row.bird, col, line_row, row.distance, row.action] ++
            [row.heard_token, row.heard_amp, row.true_bearing, row.supplied_bearing] ++
            [probs, belief],
          ","
        ) <> "\n"
      end

    IO.iodata_to_binary([header | lines])
  end

  defp manhattan({c1, r1}, {c2, r2}), do: abs(c1 - c2) + abs(r1 - r2)
end
