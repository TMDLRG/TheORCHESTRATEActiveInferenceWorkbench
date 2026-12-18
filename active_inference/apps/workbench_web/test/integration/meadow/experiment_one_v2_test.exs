defmodule WorkbenchWeb.Meadow.ExperimentOneV2Test do
  @moduledoc """
  EXPERIMENT 1 v2 — three-arm falsifiability isolation (audit anchor GW1, v1.3).

  ## Hypothesis structure

  This experiment uses the direction-only model,
  `Meadow.convergent_bearing/1`, which was ConvergentBird until December 2026.
  It does not test the current ConvergentBird; `experiment_one_test.exs` does.

  External-review GW1 (Wolpert/Gershman, v2): the v1 matching/orthogonal
  control isolated the C-vector contribution but NOT the inference
  machinery's contribution. That model's `partner_bearing` factor is
  a hand-built geometric prior — Wolpert's no-free-lunch escape made
  textual. We need a baseline that uses the **same bundle** but a
  **different planner** to isolate what Active Inference is actually
  contributing.

  ## The three arms

  All arms run on identical setup:
    - 8×8 meadow, `convergent_bearing` × 2, both `preferred_token = :t1`
    - Bird at corners {0,0} and {7,7}; initial Manhattan distance 14
    - K seeds × N ticks per seed
    - Each arm is run with the SAME seed across the three arms so the
      randomness is a controlled variable, not a free dimension

  | Arm | Action selection | Inference machinery | Hypothesis |
  |---|---|---|---|
  | 1: Active Inference | `Perceive → Plan → Act` (production) | Full VMP + EFE + softmax over policies | If much better than Arms 2/3, EFE contributes specifically |
  | 2: GreedyLoudest | `Perceive → GreedyLoudest → Act` | Pragmatic-value greedy on the same bundle | If similar to Arm 1, the bundle structure is doing the work |
  | 3: Random walk | uniform sample from action vocab | None | Floor — no inference, no prior structure exploited |

  ## Falsifiability decisions

  - **Arm 1 ≈ Arm 2 (within ~1 tile)**: the bundle's `partner_bearing`
    B-matrix structure is doing the geometric work. Active Inference is
    not contributing specific value over a one-step pragmatic greedy.
    This would be Wolpert's NFL escape made empirical, and a publishable
    finding *against* the EFE-machinery-as-special claim.
  - **Arm 1 substantially better than Arm 2**: the EFE machinery
    (epistemic value driving exploration, softmax-weighted policies)
    contributes beyond the prior. This would be empirical support for
    the active-inference-is-special claim on this task.
  - **Arms 1 and 2 both much better than Arm 3**: the bundle's prior
    structure is non-trivially effective regardless of planner. Confirms
    the prior IS doing real geometric work (not a degenerate prior).

  Either outcome is publishable. Honesty wins.

  ## What this test asserts (issue #178)

  Nothing about the hypothesis. It is an informational run of the OLD direction-only
  model, which the December 2026 study found does not approach its partner
  (`docs/decisions/bird-meadow-approach.md`, section 1). It used to assert
  "Active Inference is at most 2 tiles worse than a random walk" and call that the
  one hard claim: a recorded run with AI median 9.0 against random 7.0 passed it. That
  bound is not an effect, so it is gone; the test checks the harness only and prints
  the outcome as an observation. The effect claims for the current ConvergentBird are
  tested by `experiment_one_test.exs` (pre-registered gates, 200 seeds, tagged
  `:slow_experiment`) and, in every CI run, by
  `apps/agent_plane/test/regressions/meadow_approach_preferred_test.exs` (the
  single-decision falsifier fixed for that model).

  ## Scale parameters

  Tagged `:slow_experiment`. Smoke (default): 5 seeds × 30 ticks × 3 arms.
  Full (`MEADOW_EXPERIMENT_SCALE=full`): 30 seeds × 100 ticks × 3 arms.
  """

  use ExUnit.Case, async: false

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow}
  alias AgentPlane.Actions.{Act, GreedyLoudest, Perceive, Plan}
  alias Jido.Agent.Directive
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.Worlds.BirdMeadow

  @blanket Blanket.meadow_default()

  defp scale do
    case System.get_env("MEADOW_EXPERIMENT_SCALE") do
      "full" -> %{seeds: 30, ticks: 100}
      "quick" -> %{seeds: 12, ticks: 60}
      _ -> %{seeds: 5, ticks: 30}
    end
  end

  @tag :slow_experiment
  @tag timeout: 1_800_000
  test "three-arm comparison, informational (asserts the harness, not the hypothesis)" do
    %{seeds: n_seeds, ticks: n_ticks} = scale()

    arms = [:active_inference, :greedy_loudest, :random_walk]

    # Run all arms × seeds, collecting per-seed final distances.
    results =
      for arm <- arms, into: %{} do
        seeds_results =
          for seed <- 1..n_seeds do
            run_seed(arm, seed, ticks: n_ticks)
          end

        {arm, seeds_results}
      end

    # Compute summary stats per arm.
    summary =
      Enum.into(arms, %{}, fn arm ->
        finals = Enum.map(results[arm], & &1.final_distance)
        sing_rates = Enum.map(results[arm], & &1.sang_count) |> Enum.map(&(&1 / (n_ticks * 2)))

        {arm,
         %{
           median_final: median(finals),
           mean_final: mean(finals),
           min_final: Enum.min(finals),
           max_final: Enum.max(finals),
           sing_rate_mean: mean(sing_rates)
         }}
      end)

    IO.puts("\n" <> String.duplicate("=", 70))
    IO.puts("EXPERIMENT 1 v2 — Three-arm falsifiability isolation (GW1)")
    IO.puts("Scale: #{n_seeds} seeds × #{n_ticks} ticks × 3 arms")
    IO.puts("Setup: convergent_bearing × 2, both prefer t1, opposite corners of 8×8")
    IO.puts("Initial Manhattan distance: 14")
    IO.puts(String.duplicate("=", 70))

    Enum.each(arms, fn arm ->
      s = summary[arm]
      IO.puts("\n  ARM: #{arm}")
      IO.puts("    median final distance:  #{Float.round(s.median_final, 2)}")
      IO.puts("    mean final distance:    #{Float.round(s.mean_final, 2)}")
      IO.puts("    min/max final distance: #{s.min_final} / #{s.max_final}")
      IO.puts("    mean sing rate:         #{Float.round(s.sing_rate_mean, 3)}")
    end)

    # Compare Arms 1 vs 2 vs 3.
    a1 = summary[:active_inference]
    a2 = summary[:greedy_loudest]
    a3 = summary[:random_walk]

    IO.puts("\n  COMPARISON:")

    IO.puts(
      "    Arm 1 (AI) vs Arm 2 (greedy):  median diff = #{Float.round(a1.median_final - a2.median_final, 2)}"
    )

    IO.puts(
      "    Arm 1 (AI) vs Arm 3 (random):  median diff = #{Float.round(a1.median_final - a3.median_final, 2)}"
    )

    IO.puts(
      "    Arm 2 (greedy) vs Arm 3 (random): median diff = #{Float.round(a2.median_final - a3.median_final, 2)}"
    )

    # Sanity bounds on the measurement itself (a distance on an 8x8 grid between
    # two birds that start 14 apart) -- these cannot fail for a working world and
    # say nothing about the hypothesis; they only guard the harness.
    Enum.each(arms, fn arm ->
      s = summary[arm]
      assert s.median_final >= 0 and s.median_final <= 14, "#{arm}: median #{s.median_final}"
    end)

    # Every draw is controlled (per-seed `:rng_seed` for the AI arm's policy sampling,
    # `:rand.seed` for the random arm), so the run is reproducible; the smoke test below
    # checks that. No effect is asserted (see the moduledoc, issue #178).
    if a1.median_final > a3.median_final do
      IO.puts(
        "    NOTE: the random walk ended closer than Active Inference " <>
          "(#{a3.median_final} vs #{a1.median_final}); this model is not expected to approach."
      )
    end

    IO.puts("\n  OBSERVED OUTCOME (informational, reproducible at this scale):")
    Enum.each(outcome(a1.median_final, a2.median_final, a3.median_final), &IO.puts("    " <> &1))

    IO.puts(String.duplicate("=", 70))
  end

  @doc """
  What the three medians (final distance; lower is closer) show, as the lines printed
  under OBSERVED OUTCOME. A hypothesis is named only when the numbers support it
  (issue #178): "Active Inference contributes" needs Arm 1 more than 1.5 tiles closer
  than BOTH the greedy arm and the random walk.
  """
  def outcome(ai, greedy, random) do
    d = fn x, y -> Float.round((x - y) * 1.0, 2) end
    beats_random? = ai < random - 1.5

    cond do
      beats_random? and abs(ai - greedy) < 1.5 ->
        [
          "BUNDLE-PRIOR HYPOTHESIS: Arm 1 ≈ Arm 2 (within 1.5 tiles) and both end closer than " <>
            "the random walk (Arm 1 by #{d.(random, ai)}). The partner_bearing prior is doing " <>
            "the geometric work; the EFE machinery adds nothing measurable over greedy here."
        ]

      beats_random? and ai < greedy - 1.5 ->
        [
          "ACTIVE-INFERENCE-CONTRIBUTES HYPOTHESIS: Arm 1 ends closer than Arm 2 by " <>
            "#{d.(greedy, ai)} tiles and than the random walk by #{d.(random, ai)}. The EFE " <>
            "machinery contributes beyond the prior structure at this scale."
        ]

      beats_random? ->
        [
          "GREEDY AHEAD: Arm 1 ends closer than the random walk (by #{d.(random, ai)}) but " <>
            "Arm 2 ends closer still (by #{d.(ai, greedy)}). No Active Inference advantage."
        ]

      ai > random + 1.5 ->
        [
          "RANDOM WALK AHEAD: the random walk ends closer than Arm 1 by #{d.(ai, random)} " <>
            "tiles. No hypothesis about Active Inference is supported; this model is not " <>
            "expected to approach."
        ] ++ greedy_note(ai, greedy, d)

      true ->
        [
          "NO CLEAR DIFFERENCE FROM RANDOM: Arm 1 and the random walk end within 1.5 tiles " <>
            "(Arm 1 minus random #{d.(ai, random)}). No hypothesis about Active Inference is " <>
            "supported at this scale."
        ] ++ greedy_note(ai, greedy, d)
    end
  end

  # Arm 1 ahead of greedy while not ahead of random: say so, and why it proves nothing.
  defp greedy_note(ai, greedy, d) do
    if ai < greedy - 1.5,
      do: [
        "Arm 1 ends #{d.(greedy, ai)} tiles closer than Arm 2, which may only reflect that " <>
          "arm's failure to move, since Arm 1 does not beat the random walk."
      ],
      else: []
  end

  # Fast CI test (not `:slow_experiment`): the printed outcome never names a hypothesis
  # the numbers do not support. Arm medians as {AI, greedy, random}.
  test "the outcome names Active Inference's contribution only when AI beats both other arms" do
    contributes = "ACTIVE-INFERENCE-CONTRIBUTES"

    # The recorded failure of #178: the random walk ended closer (AI 10, random 7) while
    # AI was ahead of greedy; the old output still printed the hypothesis.
    for {ai, greedy, random} <- [{10.0, 12.0, 7.0}, {9.0, 11.0, 7.0}, {8.0, 11.0, 7.0}] do
      text = Enum.join(outcome(ai, greedy, random), " ")
      refute text =~ contributes, inspect({ai, greedy, random})
      assert text =~ "RANDOM WALK AHEAD" or text =~ "NO CLEAR DIFFERENCE FROM RANDOM"
      assert text =~ "may only reflect that arm's failure to move"
    end

    # Within 1.5 tiles of random, whatever greedy did.
    refute Enum.join(outcome(7.0, 12.0, 8.0), " ") =~ contributes

    assert [line] = outcome(4.0, 8.0, 9.0)
    assert line =~ contributes

    assert [line] = outcome(4.0, 4.5, 9.0)
    assert line =~ "BUNDLE-PRIOR"

    assert [line] = outcome(6.0, 3.0, 9.0)
    assert line =~ "GREEDY AHEAD"
  end

  # Fast CI smoke (not `:slow_experiment`): every arm is a pure function of its
  # seed, so two runs agree exactly (actions included), and different seeds take
  # different paths (asserted on the Active Inference arm's action sequences).
  test "smoke: each arm is fully determined by its seed (no uncontrolled randomness)" do
    for arm <- [:active_inference, :greedy_loudest, :random_walk] do
      assert run_seed(arm, 3, ticks: 4) == run_seed(arm, 3, ticks: 4), "#{arm} not reproducible"
    end

    runs = for seed <- 1..3, do: run_seed(:active_inference, seed, ticks: 4)

    for r <- runs do
      assert r.final_distance in 0..14
      assert r.sang_count in 0..8
    end

    # #224: before the seed reached the planner's policy sampling, every seed was
    # one fixed trajectory. Different seeds must now take different paths.
    trajectories = runs |> Enum.map(& &1.trajectory) |> Enum.uniq()
    assert length(trajectories) >= 2, "every seed took the same path: #{inspect(trajectories)}"
  end

  # -- Per-arm runners --------------------------------------------------------

  defp run_seed(:active_inference, seed, opts) do
    run_with_planner(seed, opts, &perceive_plan_act_full/2)
  end

  defp run_seed(:greedy_loudest, seed, opts) do
    run_with_planner(seed, opts, &perceive_greedy_act/2)
  end

  defp run_seed(:random_walk, seed, opts) do
    run_random_walk(seed, opts)
  end

  defp run_with_planner(seed, opts, planner_fn) do
    ticks = Keyword.fetch!(opts, :ticks)
    :rand.seed(:exsss, {seed, seed * 7, seed * 13})

    {:ok, meadow} = BirdMeadow.start_link(width: 8, height: 8)
    # `:rng_seed` makes the planner's policy sampling a pure function of
    # (seed, history, t, posterior) -- #148 -- so the seed controls the AI arm
    # (`:rand.seed` above does not reach it; the draw is not process-random).
    bundle_a =
      Meadow.convergent_bearing(width: 8, height: 8, preferred_token: :t1)
      |> Map.put(:rng_seed, seed)

    bundle_b =
      Meadow.convergent_bearing(width: 8, height: 8, preferred_token: :t1)
      |> Map.put(:rng_seed, seed + 10_000)

    :ok = BirdMeadow.add_bird(meadow, "alice", {0, 0})
    :ok = BirdMeadow.add_bird(meadow, "bob", {7, 7})

    agent_a = ActiveInferenceAgent.fresh("alice", bundle_a, @blanket)
    agent_b = ActiveInferenceAgent.fresh("bob", bundle_b, @blanket)

    {sang_count, _, _, trajectory} =
      Enum.reduce(1..ticks, {0, agent_a, agent_b, []}, fn _t, {sangs, a_a, a_b, path} ->
        {:ok, obs_a} = BirdMeadow.observe(meadow, "alice")
        {:ok, obs_b} = BirdMeadow.observe(meadow, "bob")
        {a_a2, action_a} = planner_fn.(a_a, obs_a)
        {a_b2, action_b} = planner_fn.(a_b, obs_b)

        actions = %{
          "alice" =>
            ActionPacket.new(%{t: 0, action: action_a, agent_id: "alice", blanket: @blanket}),
          "bob" => ActionPacket.new(%{t: 0, action: action_b, agent_id: "bob", blanket: @blanket})
        }

        {:ok, _} = BirdMeadow.multi_step(meadow, actions)
        sang_inc = if(sang?(action_a), do: 1, else: 0) + if sang?(action_b), do: 1, else: 0
        {sangs + sang_inc, a_a2, a_b2, [{action_a, action_b} | path]}
      end)

    snapshot = BirdMeadow.peek(meadow)
    final_distance = manhattan(snapshot.positions["alice"], snapshot.positions["bob"])
    GenServer.stop(meadow)

    %{
      sang_count: sang_count,
      final_distance: final_distance,
      trajectory: Enum.reverse(trajectory)
    }
  end

  defp run_random_walk(seed, opts) do
    ticks = Keyword.fetch!(opts, :ticks)
    :rand.seed(:exsss, {seed, seed * 7, seed * 13})

    {:ok, meadow} = BirdMeadow.start_link(width: 8, height: 8)

    :ok = BirdMeadow.add_bird(meadow, "alice", {0, 0})
    :ok = BirdMeadow.add_bird(meadow, "bob", {7, 7})

    actions_vocab = Meadow.meadow_actions()

    sang_count =
      Enum.reduce(1..ticks, 0, fn _t, sangs ->
        action_a = Enum.random(actions_vocab)
        action_b = Enum.random(actions_vocab)

        actions = %{
          "alice" =>
            ActionPacket.new(%{t: 0, action: action_a, agent_id: "alice", blanket: @blanket}),
          "bob" => ActionPacket.new(%{t: 0, action: action_b, agent_id: "bob", blanket: @blanket})
        }

        {:ok, _} = BirdMeadow.multi_step(meadow, actions)
        sangs + if(sang?(action_a), do: 1, else: 0) + if sang?(action_b), do: 1, else: 0
      end)

    snapshot = BirdMeadow.peek(meadow)
    final_distance = manhattan(snapshot.positions["alice"], snapshot.positions["bob"])
    GenServer.stop(meadow)

    %{sang_count: sang_count, final_distance: final_distance}
  end

  # -- Per-tick planners ------------------------------------------------------

  defp perceive_plan_act_full(agent, obs) do
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
    {a3, dirs} = ActiveInferenceAgent.cmd(a2, Act)
    extract_action(a3, dirs)
  end

  defp perceive_greedy_act(agent, obs) do
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, GreedyLoudest)
    {a3, dirs} = ActiveInferenceAgent.cmd(a2, Act)
    extract_action(a3, dirs)
  end

  defp extract_action(agent, dirs) do
    action =
      case Enum.find(dirs || [], &match?(%Directive.Emit{}, &1)) do
        %Directive.Emit{signal: %{data: %{action: a}}} -> a
        _ -> agent.state.last_action
      end

    {agent, action}
  end

  # -- Helpers ---------------------------------------------------------------

  defp sang?(action) when is_atom(action) do
    String.starts_with?(Atom.to_string(action), "sing_")
  end

  defp manhattan({c1, r1}, {c2, r2}), do: abs(c1 - c2) + abs(r1 - r2)

  defp mean([]), do: 0.0
  defp mean(list), do: Enum.sum(list) / length(list)

  defp median(list) do
    sorted = Enum.sort(list)
    n = length(sorted)
    mid = div(n, 2)

    cond do
      n == 0 -> 0.0
      rem(n, 2) == 1 -> Enum.at(sorted, mid) * 1.0
      true -> (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2.0
    end
  end
end
