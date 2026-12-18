defmodule WorkbenchWeb.Meadow.SongExperimentAnalysis do
  @moduledoc """
  The analysis of the Complex and Resonant experiments, fixed before either model
  was run with a partner: the sign-flip test, the bootstrap bound, the Holm
  adjustment, the measure of singing right after a heard song, and the sentences
  the Bird Meadow page may use. See
  `docs/decisions/bird-meadow-complex-resonant.md`, sections 4 and 5.
  """

  @seed 20_261_217
  @iterations 20_000
  @alpha 0.025
  @shifts [5, 6, 7, 8]
  @correction " (before correction for seven tests)"

  @doc "Arithmetic mean; 0.0 for an empty list."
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

  @doc "A gate on per-seed values that are positive when the hypothesis holds."
  def gate(diffs) do
    p = sign_flip_p(diffs)
    m = mean(diffs)
    %{mean: m, p: p, pass: p < @alpha, large: p < @alpha and m >= 1.0, upper: upper_bound(diffs)}
  end

  @doc """
  Holm-adjusted p-values for `%{name => gate}`. Each gate gains `:holm`, and
  `:noted` when it passes raw but not adjusted: a sentence resting on it then
  carries "before correction for seven tests".
  """
  def holm(gates) do
    m = map_size(gates)

    {adjusted, _} =
      gates
      |> Enum.sort_by(fn {_name, g} -> g.p end)
      |> Enum.with_index()
      |> Enum.map_reduce(0.0, fn {{name, g}, i}, running ->
        adj = max(running, min(1.0, (m - i) * g.p))
        {{name, adj}, adj}
      end)

    Map.new(adjusted, fn {name, adj} ->
      g = Map.fetch!(gates, name)
      {name, Map.merge(g, %{holm: adj, noted: g.pass and adj >= @alpha})}
    end)
  end

  @doc """
  How much more often a bird sings on a tick that starts with a heard song than
  on a silent one, less the same contrast with the heard series moved by 5 to 8
  ticks either way.

  `heard` and `sings` are booleans per tick, in order. The window runs from the
  first heard tick to the end. `raw` is the share of heard ticks in the window
  on which the bird sings, minus the share of silent ticks on which it sings.
  `shift` is the mean of that contrast over the eight moves, each on the
  overlapping part of the window, skipping moves that leave no heard or no
  silent tick. `reply = raw - shift`. A bird with no heard tick or no silent
  tick in its window has all three at 0 and `defined?: false`.
  """
  def reply(heard, sings) when length(heard) == length(sings) do
    first = Enum.find_index(heard, & &1)

    with true <- first != nil,
         h = Enum.drop(heard, first),
         s = Enum.drop(sings, first),
         raw when raw != nil <- contrast(s, h) do
      nulls =
        for k <- @shifts,
            # heard moved later by k, then earlier by k
            c <- [
              contrast(Enum.drop(s, k), Enum.drop(h, -k)),
              contrast(Enum.drop(s, -k), Enum.drop(h, k))
            ],
            c != nil,
            do: c

      shift = mean(nulls)
      %{reply: raw - shift, raw: raw, shift: shift, defined?: true}
    else
      _ -> %{reply: 0.0, raw: 0.0, shift: 0.0, defined?: false}
    end
  end

  defp contrast(sings, heard) do
    {on, off} = sings |> Enum.zip(heard) |> Enum.split_with(&elem(&1, 1))

    if on == [] or off == [] do
      nil
    else
      share = fn pairs -> Enum.count(pairs, &elem(&1, 0)) / length(pairs) end
      share.(on) - share.(off)
    end
  end

  defp pct(x), do: "#{round(x * 100)}%"
  defp points(x), do: "#{Float.round(x * 100, 1)}"
  defp tiles(x), do: "#{Float.round(x * 1.0, 2)}"
  defp noted(gates), do: if(Enum.any?(gates, & &1[:noted]), do: @correction, else: "")
  defp with_note(sentence, gates), do: String.trim_trailing(sentence, ".") <> noted(gates) <> "."

  @doc """
  The Complex sentences, by first match. `gates`: `valid`, `c1`, `c2` (from
  `gate/1`, `c1` and `c2` after `holm/1`), `c3: %{pass, k_same, k_different}`.
  `fig`: `toward`, `hold`, `toward_is_top?` (arm A's shares on ticks where a bird
  hears the song it prefers, soft or medium), `lean_pref`, `lean_diff`.
  """
  def complex_sentences(%{valid: valid, c1: c1, c2: c2, c3: c3}, fig) do
    always =
      "A Complex bird is a Convergent bird with one more belief: that its partner sings the " <>
        "song this bird prefers, or a different one. 8x8, two birds starting 4 apart, 120 ticks, " <>
        "200 runs; each assumes one randomly moving partner. " <>
        cond do
          fig.toward_is_top? and fig.hold > fig.toward ->
            "Hearing the song it prefers 2 to 4 tiles away, stepping toward the partner is the " <>
              "most probable single action (#{pct(fig.toward)}), but holding still (stay or sing, " <>
              "#{pct(fig.hold)}) is more likely. "

          true ->
            "Hearing the song it prefers 2 to 4 tiles away, a bird stepped toward the partner " <>
              "#{pct(fig.toward)} of the time and held still (stay or sing) #{pct(fig.hold)}. "
        end <>
        "Singing changes nothing a Complex bird's model predicts, so it is chosen exactly as " <>
        "often as staying put."

    closer? = c1.large and c2.large

    result =
      cond do
        not valid.large ->
          ["The test could not tell whether Complex birds with a shared song stay closer."]

        closer? ->
          [with_note("With a shared song, Complex birds stayed closer.", [c1, c2])]

        c1.pass and c2.pass ->
          [
            with_note(
              "With a shared song, Complex birds stayed slightly closer (#{tiles(c1.mean)} tiles).",
              [c1, c2]
            )
          ]

        c2.pass ->
          [
            with_note(
              "Complex birds stayed closer than random movers; sharing a song was not shown to be why.",
              [c2]
            )
          ]

        c1.pass ->
          [
            with_note(
              "Shared-song Complex birds stayed closer than different-song ones, but were not " <>
                "shown to beat random movers.",
              [c1]
            )
          ]

        true ->
          ["A shared song was not shown to keep Complex birds closer."]
      end

    size =
      cond do
        not valid.large or closer? -> []
        c1.upper < 1.0 -> ["A shared song did not bring them a full tile closer."]
        true -> ["This test could not rule out a gain of a tile or more."]
      end

    earlier =
      "ConvergentBirds, whose model has no other song in it, gained 0.51 tiles in the earlier " <>
        "run (other seeds); the two kinds of bird were not run on the same seeds, and this " <>
        "experiment does not compare them."

    belief =
      if c3.pass do
        [
          "After hearing the partner sing, a Complex bird's belief about whether the partner " <>
            "sings the song it prefers put probability #{tiles(mean([c3.k_same, c3.k_different]))}, " <>
            "on average, on the true answer. This follows from how the model is built; it is a " <>
            "check, not a finding."
        ]
      else
        []
      end

    lean =
      if fig.lean_diff > 0.0 do
        "On first hearing a song 2 to 4 tiles away, a Complex bird leans toward the partner about " <>
          "#{Float.round(fig.lean_pref / fig.lean_diff, 1)} times as strongly when the song is the " <>
          "one it prefers as when it is a different song. The smaller lean is not a preference: " <>
          "nearer, what the bird hears tells it more about where the partner is."
      else
        "On first hearing a song 2 to 4 tiles away, a Complex bird's lean toward the partner was " <>
          "#{points(fig.lean_pref)} points when the song was the one it prefers and " <>
          "#{points(fig.lean_diff)} when it was a different song."
      end

    [always] ++ result ++ size ++ [earlier] ++ belief ++ [lean]
  end

  @doc """
  The Resonant sentences, by first match. `gates`: `valid: %{pass}`, and `s1`,
  `s2`, `s3`, `s4`, `u1` after `holm/1`. `fig` holds the run's figures: `a`, `b`
  (how often the partner sang next after a bird sang right after a song, and
  after it sang into silence); `x`, `y` (arm A: singing on heard and on silent
  ticks), `xz`, `yz` (the same with no preferred song), `xu`, `yu` (the same for
  birds built to believe any song of theirs is followed); `sing`, `sing_is_top?`
  and `toward` (arm A after the song it prefers), `toward_other` (arm B after a
  different song), `tie_silent` and `tie_other` (singing minus staying put).
  """
  def resonant_sentences(%{valid: valid, s1: s1, s2: s2, s3: s3, s4: s4, u1: u1}, fig) do
    belief =
      "A Resonant bird is built with one fixed belief about its partner: if the bird sings right " <>
        "after hearing the partner sing the song it prefers, the partner is more likely to be " <>
        "heard singing again two ticks later (1 chance in 2, not 1 in 6). The belief is given, " <>
        "not learned, and it is not accurate: a partner built the same way sings after any such " <>
        "song it hears, whether or not that song came right after its own. Measured: after a " <>
        "bird sang right after a song its partner sang next #{pct(fig.a)} of the time; after a " <>
        "bird sang into silence, #{pct(fig.b)}."

    top =
      if fig.sing_is_top?,
        do: "so singing is then the most probable action",
        else: "and a bird then sang"

    toward =
      if fig.toward < fig.toward_other do
        ", and stepping toward the partner is less likely (#{pct(fig.toward)}) than after a " <>
          "different song (#{pct(fig.toward_other)})."
      else
        "; it stepped toward the partner #{pct(fig.toward)} of the time, and " <>
          "#{pct(fig.toward_other)} after a different song."
      end

    tie =
      if abs(fig.tie_silent) <= 0.02 and abs(fig.tie_other) <= 0.02 do
        " After silence or a different song, singing is again as likely as staying put, to within 2 points."
      else
        " After silence, singing was #{points(fig.tie_silent)} points more frequent than staying " <>
          "put; after a different song, #{points(fig.tie_other)}."
      end

    model =
      "In the model, singing right after that song raises the chance of hearing the preferred " <>
        "song again, #{top} (#{pct(fig.sing)})" <> toward <> tie

    scope =
      "4x4, two birds, 60 ticks, 60 runs; each assumes one partner. On this meadow a bird always " <>
        "hears its partner sing."

    against = fn x, y -> if x > y, do: " (#{pct(x)} against #{pct(y)})", else: "" end

    result =
      cond do
        not valid.pass ->
          [
            "The test could not tell whether Resonant birds sing more often right after hearing a song."
          ]

        s1.pass and s2.pass ->
          [
            with_note(
              "Resonant birds sang more often right after hearing a song than after silence" <>
                against.(fig.x, fig.y) <> ", and more than birds built without that belief.",
              [s1, s2]
            ),
            if(s3.pass,
              do:
                with_note(
                  "They did so more after the song they prefer than after a different song.",
                  [s3]
                ),
              else: "This was not shown to depend on which song they heard."
            ),
            if(s4.pass,
              do: with_note("Preferring the song added to it.", [s4]),
              else: "It was not shown to depend on the preference."
            ),
            flat(fig),
            if(u1.pass,
              do:
                with_note(
                  "Birds built to believe that any song of theirs is followed in this way, not " <>
                    "only one sung right after the partner's, did this less (a difference of " <>
                    "#{points(fig.xu - fig.yu)} points, against #{points(fig.x - fig.y)}).",
                  [u1]
                ),
              else:
                "The 'right after the partner's song' part of the belief was not shown to matter."
            ),
            "Two birds built with this belief each sang more often right after the other's song. " <>
              "That is all the experiment shows. It is not evidence that the birds communicate, " <>
              "and nothing in them resonates."
          ]

        s1.pass ->
          [
            with_note(
              "Resonant birds sang more often right after hearing a song than after silence" <>
                against.(fig.x, fig.y) <>
                ", but were not shown to do so more than birds built without that belief.",
              [s1]
            ),
            flat(fig)
          ]

        true ->
          [
            "Resonant birds were not shown to sing more often right after hearing a song than after silence."
          ]
      end

    [belief, model, scope] ++ result
  end

  defp flat(fig) do
    if fig.xz > fig.yz do
      "Birds built with no preferred song also sang more often right after a song " <>
        "(#{pct(fig.xz)} against #{pct(fig.yz)}); that part does not come from the preference."
    else
      "Birds built with no preferred song sang on #{pct(fig.xz)} of the ticks right after a song " <>
        "and on #{pct(fig.yz)} of silent ticks."
    end
  end
end

defmodule WorkbenchWeb.Meadow.SongExperimentTest do
  @moduledoc """
  The Complex and Resonant experiments: design in
  `docs/decisions/bird-meadow-complex-resonant.md`, section 4, fixed before either
  model was run with a partner. The assertions check the harness, never the
  hypothesis.

  Complex: 8x8, two birds starting 4 apart, 120 ticks, seeds 1001 to 1200. Arms
  `same` (both prefer t1), `different` (t1 and t3), `random_walk` and `follower`
  (scripted).

  Resonant: 4x4, two birds on distinct tiles, 60 ticks, seeds 1001 to 1060. Arms
  `same`, `different`, `no_raise` (built with no raised singing rate),
  `any_song` (built to believe any song of theirs may be followed) and `flat`
  (no preferred song); scripted, on seeds 1001 to 1200: `answerer` and `walk4`.

  ## Running it

  Tagged `:slow_experiment`; run with `--only slow_experiment`. Settings, all
  environment variables:

    * `SONG_EXPERIMENT_SCALE` — `smoke` (default: 3 seeds, 12 ticks, no verdict)
      or `full`.
    * `SONG_EXPERIMENT_MODEL` — `song` (default at full scale) or `convergent`
      (the default for smoke): ConvergentBirds stand in for both tiers, to debug
      the harness without running the models under test.
    * `SONG_EXPERIMENT_TIER` — `complex`, `resonant` or `both` (default).
    * `SONG_EXPERIMENT_SEEDS` — `from-to`, to run a block of seeds. A block
      prints row counts and hashes only.
    * `SONG_EXPERIMENT_DIR` — where traces and the freeze receipt go (required
      at full scale).
    * `SONG_EXPERIMENT_ANALYSE=1` — run nothing; analyse the traces in the
      directory. Refused until every run of both tiers is there.
    * `SONG_EXPERIMENT_WORKERS` — runs at once (default 13).
    * `SONG_EXPERIMENT_ONLY=scripted` — run the scripted arms alone and print the
      two validity checks. No model is run, so it may be used before the freeze.

  A full run writes `freeze.txt` (time, commit, `git status`, and the SHA-256 of
  the packet and of every file the run loads) before the first run, checks the
  hashes again at the end of every block, and fails if any changed.
  """

  use ExUnit.Case, async: false

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow, BundleBuilder.MeadowSong}
  alias AgentPlane.Actions.{Act, Perceive, Plan}
  alias Jido.Agent.Directive
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorkbenchWeb.Meadow.SongExperimentAnalysis, as: Analysis
  alias WorkbenchWeb.MeadowLive.Index, as: Page
  alias WorldPlane.Meadows
  alias WorldPlane.Worlds.BirdMeadow

  @blanket Blanket.meadow_default()
  @moves [:move_north, :move_south, :move_east, :move_west]
  @six [:stay | @moves] ++ [:sing_t1]
  @opposite %{north: :south, south: :north, east: :west, west: :east}
  @sideways %{
    north: [:east, :west],
    south: [:east, :west],
    east: [:north, :south],
    west: [:north, :south]
  }

  @tiers %{
    complex: %{
      meadow: :bird_meadow_8x8,
      ticks: 120,
      agent_arms: [:same, :different],
      scripted_arms: [:random_walk, :follower],
      agent_seeds: 1001..1200,
      scripted_seeds: 1001..1200
    },
    resonant: %{
      meadow: :bird_meadow_4x4,
      ticks: 60,
      agent_arms: [:same, :different, :no_raise, :any_song, :flat],
      scripted_arms: [:answerer, :walk4],
      agent_seeds: 1001..1060,
      scripted_seeds: 1001..1200
    }
  }

  @columns ~w(tier arm seed tick bird token col row distance action blocked sang heard_token
              heard_amp heard_bearing p_stay p_north p_south p_east p_west p_sing p_mine p_sang p_due)

  # Every file a run loads, relative to `active_inference/`.
  @frozen ~w(
    docs/decisions/bird-meadow-complex-resonant.md
    apps/agent_plane/lib/agent_plane/bundle_builder/meadow_song.ex
    apps/agent_plane/lib/agent_plane/bundle_builder/meadow_offset.ex
    apps/agent_plane/lib/agent_plane/bundle_builder/meadow.ex
    apps/agent_plane/lib/agent_plane/bundle_builder.ex
    apps/agent_plane/lib/agent_plane/meadow_heard_obs_adapter.ex
    apps/agent_plane/lib/agent_plane/active_inference_agent.ex
    apps/agent_plane/lib/agent_plane/prior.ex
    apps/agent_plane/lib/agent_plane/halt_on_error.ex
    apps/agent_plane/lib/agent_plane/actions/perceive.ex
    apps/agent_plane/lib/agent_plane/actions/plan.ex
    apps/agent_plane/lib/agent_plane/actions/act.ex
    apps/active_inference_core/lib/active_inference_core/discrete_time.ex
    apps/active_inference_core/lib/active_inference_core/math.ex
    apps/world_plane/lib/world_plane/meadows.ex
    apps/world_plane/lib/world_plane/worlds/bird_meadow.ex
    apps/world_plane/lib/world_plane/worlds/bird_meadow/hearing_model.ex
    apps/world_plane/lib/world_plane/worlds/bird_meadow/observation_encoder.ex
    apps/shared_contracts/lib/shared_contracts/blanket.ex
    apps/workbench_web/lib/workbench_web/live/meadow_live/index.ex
    apps/workbench_web/test/integration/meadow/song_experiment_test.exs
    apps/workbench_web/test/integration/meadow/song_experiment_recompute.exs
  )

  @root Path.expand("../../../../..", __DIR__)

  # -- The analysis, on made-up numbers -------------------------------------------

  describe "the analysis" do
    test "the sign-flip test separates a consistent gain from noise around zero" do
      assert Analysis.sign_flip_p(List.duplicate(1.0, 10)) < 0.005
      assert Analysis.sign_flip_p([1.0, -1.0, 2.0, -2.0, 0.5, -0.5]) > 0.3
      assert_in_delta Analysis.upper_bound(List.duplicate(0.4, 8)), 0.4, 1.0e-9
    end

    test "Holm adjusts, and marks a gate that passes only before correction" do
      g = fn p -> %{p: p, pass: p < 0.025, mean: 1.0, large: false, upper: 0.0} end
      got = Analysis.holm(%{a: g.(0.001), b: g.(0.02), c: g.(0.5)})

      assert_in_delta got.a.holm, 0.003, 1.0e-12
      assert_in_delta got.b.holm, 0.04, 1.0e-12
      assert_in_delta got.c.holm, 0.5, 1.0e-12
      refute got.a.noted
      assert got.b.noted
      refute got.c.noted
    end

    test "singing right after a heard song: counted, and not confused with drift" do
      # Sings exactly on the tick after each heard tick's start: raw 1, nothing at other lags.
      heard = for t <- 1..60, do: rem(t, 9) == 0
      r = Analysis.reply(heard, heard)
      assert r.defined? and r.raw == 1.0 and r.reply > 0.8

      # Never sings: 0.
      never = Analysis.reply(heard, List.duplicate(false, 60))
      assert never.defined? and never.raw == 0.0 and never.reply == 0.0

      # Never hears anything, or hears on every tick of its window: 0, and counted as undefined.
      for unheard <- [List.duplicate(false, 60), List.duplicate(true, 60)] do
        got = Analysis.reply(unheard, heard)
        assert got.reply == 0.0 and not got.defined?
      end

      # The window starts at the first heard tick: what happened before it does not count.
      early = List.duplicate(true, 10) ++ List.duplicate(false, 50)
      late_heard = List.duplicate(false, 10) ++ heard
      assert Analysis.reply(late_heard, early ++ List.duplicate(false, 10)).raw == 0.0
    end

    test "a bird that only sings more as time goes on scores about nothing" do
      # Scripted stand-ins, 400 runs each: a drifting singer and a true answerer.
      rng = :rand.seed_s(:exsss, {7, 7, 7})

      {values, _} =
        Enum.map_reduce(1..400, rng, fn _, rng ->
          {heard, rng} =
            Enum.map_reduce(1..60, rng, fn _, r ->
              {u, r} = :rand.uniform_s(r)
              {u < 0.3, r}
            end)

          {drift, rng} =
            Enum.map_reduce(1..60, rng, fn t, r ->
              {u, r} = :rand.uniform_s(r)
              {u < 0.05 + 0.006 * t, r}
            end)

          {answer, rng} =
            Enum.map_reduce(heard, rng, fn h, r ->
              {u, r} = :rand.uniform_s(r)
              {u < if(h, do: 0.5, else: 1 / 6), r}
            end)

          {{Analysis.reply(heard, drift).reply, Analysis.reply(heard, answer).reply}, rng}
        end)

      {drift, answer} = Enum.unzip(values)
      assert abs(Analysis.mean(drift)) < 0.02
      assert_in_delta Analysis.mean(answer), 1 / 3, 0.03
    end

    test "each pattern of Complex gates gives the sentence fixed for it" do
      yes = %{pass: true, large: true, upper: 2.0, mean: 1.4, noted: false}
      small = %{pass: true, large: false, upper: 0.8, mean: 0.31, noted: false}
      no = %{pass: false, large: false, upper: 0.5, mean: 0.1, noted: false}
      c3 = %{pass: true, k_same: 0.99, k_different: 0.97}
      fig = %{toward: 0.2, hold: 0.34, toward_is_top?: true, lean_pref: 0.06, lean_diff: 0.02}
      gates = %{valid: yes, c1: yes, c2: yes, c3: c3}

      [always, result | rest] = Analysis.complex_sentences(gates, fig)

      assert always =~
               "is the most probable single action (20%), but holding still (stay or sing, 34%) is more likely."

      assert result == "With a shared song, Complex birds stayed closer."
      refute Enum.any?(rest, &(&1 =~ "full tile"))
      assert Enum.any?(rest, &(&1 =~ "put probability 0.98, on average, on the true answer"))
      assert Enum.any?(rest, &(&1 =~ "about 3.0 times as strongly"))
      assert Enum.any?(rest, &(&1 =~ "this experiment does not compare them"))

      assert [
               _,
               "With a shared song, Complex birds stayed slightly closer (0.31 tiles).",
               "A shared song did not bring them a full tile closer." | _
             ] =
               Analysis.complex_sentences(%{gates | c1: small}, fig)

      assert [
               _,
               "With a shared song, Complex birds stayed slightly closer (0.31 tiles) (before correction for seven tests)."
               | _
             ] =
               Analysis.complex_sentences(%{gates | c1: %{small | noted: true}}, fig)

      assert [
               _,
               "Complex birds stayed closer than random movers; sharing a song was not shown to be why."
               | _
             ] =
               Analysis.complex_sentences(%{gates | c1: no}, fig)

      assert [
               _,
               "Shared-song Complex birds stayed closer than different-song ones, but were not shown to beat random movers."
               | _
             ] =
               Analysis.complex_sentences(%{gates | c2: no}, fig)

      assert [
               _,
               "A shared song was not shown to keep Complex birds closer.",
               "A shared song did not bring them a full tile closer." | _
             ] =
               Analysis.complex_sentences(%{gates | c1: no, c2: no}, fig)

      assert [
               _,
               "The test could not tell whether Complex birds with a shared song stay closer.",
               earlier | _
             ] =
               Analysis.complex_sentences(%{gates | valid: small}, fig)

      assert earlier =~ "ConvergentBirds"

      # Figures decide clauses; a failed C3 prints no belief sentence; no ratio without a positive lean.
      plain =
        Analysis.complex_sentences(%{gates | c3: %{c3 | pass: false}}, %{
          fig
          | toward_is_top?: false,
            lean_diff: -0.01
        })

      assert hd(plain) =~
               "a bird stepped toward the partner 20% of the time and held still (stay or sing) 34%."

      refute Enum.any?(plain, &(&1 =~ "true answer"))

      assert List.last(plain) =~
               "6.0 points when the song was the one it prefers and -1.0 when it was a different song"
    end

    test "each pattern of Resonant gates gives the sentence fixed for it" do
      yes = %{pass: true, noted: false}
      no = %{pass: false, noted: false}
      gates = %{valid: %{pass: true}, s1: yes, s2: yes, s3: yes, s4: yes, u1: yes}

      fig = %{
        a: 0.4,
        b: 0.17,
        x: 0.45,
        y: 0.17,
        xz: 0.24,
        yz: 0.17,
        xu: 0.4,
        yu: 0.42,
        sing: 0.46,
        sing_is_top?: true,
        toward: 0.14,
        toward_other: 0.19,
        tie_silent: 0.004,
        tie_other: -0.01
      }

      [belief, model, scope | result] = Analysis.resonant_sentences(gates, fig)

      assert belief =~
               "its partner sang next 40% of the time; after a bird sang into silence, 17%."

      assert model =~
               "so singing is then the most probable action (46%), and stepping toward the partner is less likely (14%) than after a different song (19%)."

      assert model =~ "to within 2 points."
      assert scope =~ "4x4, two birds, 60 ticks, 60 runs"

      assert result == [
               "Resonant birds sang more often right after hearing a song than after silence (45% against 17%), and more than birds built without that belief.",
               "They did so more after the song they prefer than after a different song.",
               "Preferring the song added to it.",
               "Birds built with no preferred song also sang more often right after a song (24% against 17%); that part does not come from the preference.",
               "Birds built to believe that any song of theirs is followed in this way, not only one sung right after the partner's, did this less (a difference of -2.0 points, against 28.0).",
               "Two birds built with this belief each sang more often right after the other's song. That is all the experiment shows. It is not evidence that the birds communicate, and nothing in them resonates."
             ]

      failed = Analysis.resonant_sentences(%{gates | s3: no, s4: no, u1: no}, fig) |> Enum.drop(3)
      assert Enum.at(failed, 1) == "This was not shown to depend on which song they heard."
      assert Enum.at(failed, 2) == "It was not shown to depend on the preference."

      assert Enum.at(failed, 4) ==
               "The 'right after the partner's song' part of the belief was not shown to matter."

      assert [_, _, _, only, _flat] = Analysis.resonant_sentences(%{gates | s2: no}, fig)
      assert only =~ "but were not shown to do so more than birds built without that belief."

      assert [
               _,
               _,
               _,
               "Resonant birds were not shown to sing more often right after hearing a song than after silence."
             ] =
               Analysis.resonant_sentences(%{gates | s1: no}, fig)

      assert [
               _,
               _,
               _,
               "The test could not tell whether Resonant birds sing more often right after hearing a song."
             ] =
               Analysis.resonant_sentences(%{gates | valid: %{pass: false}}, fig)

      # Figures decide clauses.
      [_, model | _] =
        Analysis.resonant_sentences(gates, %{
          fig
          | sing_is_top?: false,
            toward: 0.2,
            tie_silent: 0.05
        })

      refute model =~ "most probable action"
      refute model =~ "less likely"
      refute model =~ "to within 2 points"
      assert model =~ "After silence, singing was 5.0 points more frequent than staying put"
    end
  end

  # -- The experiment ---------------------------------------------------------------

  @tag :slow_experiment
  @tag timeout: 172_800_000
  test "Complex and Resonant birds, against their controls" do
    scale = System.get_env("SONG_EXPERIMENT_SCALE", "smoke")

    model =
      System.get_env("SONG_EXPERIMENT_MODEL", if(scale == "full", do: "song", else: "convergent"))

    dir =
      System.get_env("SONG_EXPERIMENT_DIR") ||
        Path.join(System.tmp_dir!(), "song_experiment_#{scale}_#{model}")

    File.mkdir_p!(dir)

    tiers =
      case System.get_env("SONG_EXPERIMENT_TIER", "both") do
        "both" -> [:complex, :resonant]
        one -> [String.to_existing_atom(one)]
      end

    block = seed_block()
    scripted_only? = System.get_env("SONG_EXPERIMENT_ONLY") == "scripted"

    plan =
      for tier <- tiers,
          {arm, seed} <- runs(tier, scale, block),
          not scripted_only? or scripted?(tier, arm),
          do: {tier, arm, seed}

    verdict? = scale == "full" and model == "song"

    cond do
      System.get_env("SONG_EXPERIMENT_ANALYSE") == "1" ->
        analyse(dir, scale, verdict?)

      scripted_only? ->
        results =
          for {tier, arm, seed} <- plan,
              do: {tier, arm, seed, run(tier, arm, seed, ticks(tier, scale))}

        validity(results)

      true ->
        if scale == "full", do: freeze!(dir)
        started = System.monotonic_time(:second)
        bundles = bundles(tiers, model)
        if model == "song", do: assert_what_ships!(bundles)
        # Shared, not copied into each run's process: the models are tens of megabytes each.
        :persistent_term.put({__MODULE__, :bundles}, bundles)

        results =
          plan
          |> Task.async_stream(
            fn {tier, arm, seed} ->
              {tier, arm, seed, run(tier, arm, seed, ticks(tier, scale))}
            end,
            timeout: :infinity,
            max_concurrency: workers(),
            ordered: true
          )
          |> Enum.map(fn {:ok, result} -> result end)

        # Harness integrity. Nothing here asserts the hypothesis.
        assert length(results) == length(plan)

        for {tier, arm, seed, rows} <- results do
          assert length(rows) == 2 * ticks(tier, scale), "#{tier} #{arm} #{seed}"
        end

        # A scripted run is a pure function of its seed.
        for tier <- tiers, arm = hd(@tiers[tier].scripted_arms) do
          case Enum.find(results, &match?({^tier, ^arm, _seed, _rows}, &1)) do
            {_, _, seed, rows} -> assert run(tier, arm, seed, ticks(tier, scale)) == rows
            nil -> :ok
          end
        end

        for tier <- tiers do
          part =
            for {^tier, arm, seed, rows} <- results,
                row <- rows,
                do: csv_line(tier, arm, seed, row)

          name = "trace_#{tier}_#{block_name(block)}.csv"
          body = IO.iodata_to_binary([Enum.join(@columns, ","), "\n" | part])
          File.write!(Path.join(dir, name), body)
          IO.puts("  #{name}: #{length(part)} rows, sha256 #{sha(body)}")
        end

        if scale == "full", do: check_freeze!(dir)

        IO.puts(
          "  #{length(plan)} runs in #{System.monotonic_time(:second) - started}s, #{workers()} at once, model #{model}"
        )

        if block == nil and tiers == [:complex, :resonant],
          do: analyse(dir, scale, verdict?),
          else: IO.puts("  (a block: no analysis until every run of both tiers is there)")
    end
  end

  # The two validity checks, from scripted birds alone.
  defp validity(results) do
    arm = fn tier, arm ->
      for {^tier, ^arm, seed, rows} <- results, into: %{}, do: {seed, rows}
    end

    m1 = fn rows -> Analysis.mean(distances(rows)) end
    reply = fn runs -> for {_seed, rows} <- Enum.sort(runs), do: run_reply(rows).reply end

    if (walk = arm.(:complex, :random_walk)) != %{} do
      g = Analysis.gate(paired(walk, arm.(:complex, :follower), m1))

      IO.puts(
        "  scripted only, #{map_size(walk)} runs. Valid-C (random_walk - follower): mean=#{r4(g.mean)} p=#{Float.round(g.p, 5)} pass=#{g.pass} at_least_1_tile=#{g.large}"
      )
    end

    if (answerer = arm.(:resonant, :answerer)) != %{} do
      g = Analysis.gate(reply.(answerer))
      walk = Analysis.mean(reply.(arm.(:resonant, :walk4)))

      IO.puts(
        "  scripted only, #{map_size(answerer)} runs. Valid-S: answerer mean=#{r4(g.mean)} p=#{Float.round(g.p, 5)}; walk4 mean=#{r4(walk)}; pass=#{g.pass and g.mean >= 0.2 and abs(walk) <= 0.02}"
      )
    end
  end

  # -- What is run -----------------------------------------------------------------

  defp seed_block do
    case System.get_env("SONG_EXPERIMENT_SEEDS") do
      nil ->
        nil

      text ->
        [from, to] = text |> String.split("-") |> Enum.map(&String.to_integer/1)
        from..to//1
    end
  end

  defp block_name(nil), do: "all"
  defp block_name(from..to//_), do: "#{from}_#{to}"

  defp workers, do: String.to_integer(System.get_env("SONG_EXPERIMENT_WORKERS", "13"))

  defp ticks(tier, "full"), do: @tiers[tier].ticks
  defp ticks(_tier, _smoke), do: 12

  defp seeds(tier, kind, "full"), do: Map.fetch!(@tiers[tier], kind)
  defp seeds(_tier, _kind, _smoke), do: 1001..1003

  defp runs(tier, scale, block) do
    in_block? = fn seed -> block == nil or seed in block end

    for(
      {arms, kind} <- [agent_arms: :agent_seeds, scripted_arms: :scripted_seeds],
      arm <- @tiers[tier][arms],
      seed <- seeds(tier, kind, scale),
      in_block?.(seed),
      do: {arm, seed}
    )
  end

  defp scripted?(tier, arm), do: arm in @tiers[tier].scripted_arms

  # The two birds of an arm: {preferred song, model variant}.
  defp birds_of(:different), do: [{:t1, :normal}, {:t3, :normal}]

  defp birds_of(variant) when variant in [:no_raise, :any_song, :flat],
    do: [{:t1, variant}, {:t1, variant}]

  defp birds_of(_arm), do: [{:t1, :normal}, {:t1, :normal}]

  defp page_opts(spec, token),
    do: [
      width: spec.width,
      height: spec.height,
      preferred_token: token,
      walls: spec.walls,
      d_max: spec.d_max
    ]

  defp bundles(tiers, model) do
    for tier <- tiers, token <- [:t1, :t3], variant <- variants(tier), into: %{} do
      spec = Meadows.fetch(@tiers[tier].meadow)
      {{tier, token, variant}, build(model, tier, variant, spec, token)}
    end
  end

  defp variants(:complex), do: [:normal]
  defp variants(:resonant), do: [:normal, :no_raise, :any_song, :flat]

  # The models under test. Arm `same` is built by the page's own call.
  defp build("song", tier, :normal, spec, token),
    do: Page.build_bundle(%{tier: tier, preferred_token: token}, spec)

  defp build("song", :resonant, :no_raise, spec, token),
    do: Meadow.resonant(page_opts(spec, token) ++ [p_answer: 1 / 6])

  defp build("song", :resonant, :any_song, spec, token),
    do: Meadow.resonant(page_opts(spec, token) ++ [answer_needs_song: false])

  defp build("song", :resonant, :flat, spec, token),
    do: Meadow.resonant(page_opts(spec, token) ++ [preference_strength: 0.0])

  # Stand-ins for debugging the harness: ConvergentBirds in every agent arm.
  defp build("convergent", _tier, :flat, spec, token),
    do: Meadow.convergent(page_opts(spec, token) ++ [preference_strength: 0.0])

  defp build("convergent", _tier, _variant, spec, token),
    do: Meadow.convergent(page_opts(spec, token))

  defp assert_what_ships!(bundles) do
    core = &Map.drop(&1, [:bundle_id, :meadow_meta])

    for {{tier, token, :normal}, bundle} <- bundles do
      page =
        Page.build_bundle(
          %{tier: tier, preferred_token: token},
          Meadows.fetch(@tiers[tier].meadow)
        )

      assert Map.delete(bundle, :bundle_id) == Map.delete(page, :bundle_id)
      assert Map.keys(bundle) -- Map.keys(page) == []
    end

    for {{:resonant, token, variant}, bundle} <- bundles, variant != :normal do
      normal = Map.fetch!(bundles, {:resonant, token, :normal})
      only = if variant == :flat, do: :c, else: :b

      assert Map.delete(core.(bundle), only) == Map.delete(core.(normal), only),
             "#{variant} differs beyond #{only}"

      refute Map.fetch!(bundle, only) == Map.fetch!(normal, only)
    end

    :ok
  end

  # -- One run ----------------------------------------------------------------------

  defp stream(seed, role), do: :rand.seed_s(:exsss, {seed, :erlang.phash2(role), 20_261_217})

  defp manhattan({c1, r1}, {c2, r2}), do: abs(c1 - c2) + abs(r1 - r2)

  # Complex: an ordered pair of tiles four apart. Resonant: two distinct tiles. The
  # same pair for every arm of a seed.
  defp start_pair(:complex, spec, seed) do
    tiles = for r <- 0..(spec.height - 1), c <- 0..(spec.width - 1), do: {c, r}
    pairs = for a <- tiles, b <- tiles, manhattan(a, b) == 4, do: {a, b}
    {i, _rng} = :rand.uniform_s(length(pairs), stream(seed, :start))
    Enum.at(pairs, i - 1)
  end

  defp start_pair(:resonant, spec, seed) do
    tiles = for r <- 0..(spec.height - 1), c <- 0..(spec.width - 1), do: {c, r}
    pairs = for a <- tiles, b <- tiles, a != b, do: {a, b}
    {i, _rng} = :rand.uniform_s(length(pairs), stream(seed, :start))
    Enum.at(pairs, i - 1)
  end

  defp run(tier, arm, seed, ticks) do
    spec = Meadows.fetch(@tiers[tier].meadow)
    {pos_a, pos_b} = start_pair(tier, spec, seed)
    {:ok, meadow} = Meadows.start(spec.id)
    :ok = BirdMeadow.add_bird(meadow, "a", pos_a)
    :ok = BirdMeadow.add_bird(meadow, "b", pos_b)

    birds =
      for {{id, role}, {token, variant}} <- Enum.zip([{"a", :a}, {"b", :b}], birds_of(arm)) do
        agent =
          unless scripted?(tier, arm) do
            rng_seed = if role == :a, do: seed, else: seed + 10_000

            bundle =
              {__MODULE__, :bundles}
              |> :persistent_term.get()
              |> Map.fetch!({tier, token, variant})
              |> Map.put(:rng_seed, rng_seed)

            ActiveInferenceAgent.fresh(id, bundle, @blanket)
          end

        %{id: id, arm: arm, token: token, agent: agent, rng: stream(seed, {:bird, role})}
      end

    {rows, _birds} =
      Enum.map_reduce(1..ticks, birds, fn t, birds ->
        decided = Enum.map(birds, &decide(&1, meadow))

        actions =
          Map.new(decided, fn {bird, row} ->
            {bird.id,
             ActionPacket.new(%{t: 0, action: row.chosen, agent_id: bird.id, blanket: @blanket})}
          end)

        {:ok, _} = BirdMeadow.multi_step(meadow, actions)
        world = BirdMeadow.peek(meadow)
        last = List.last(world.history)
        distance = manhattan(world.positions["a"], world.positions["b"])

        tick_rows =
          for {bird, row} <- decided do
            # What the world recorded, not what the bird meant to do.
            recorded = last.actions[bird.id].action
            ^recorded = row.chosen

            Map.merge(row, %{
              tick: t,
              action: recorded,
              blocked: Enum.any?(last.stays, &match?({id, {:blocked, _}} when id == bird.id, &1)),
              sang: Enum.any?(last.song_events, &(&1.agent_id == bird.id)),
              position: world.positions[bird.id],
              distance: distance
            })
          end

        {tick_rows, Enum.map(decided, &elem(&1, 0))}
      end)

    GenServer.stop(meadow)
    List.flatten(rows)
  end

  defp decide(bird, meadow) do
    {:ok, obs} = BirdMeadow.observe(meadow, bird.id)
    heard = obs.channels
    {bird, choice} = choose(bird, obs)

    row =
      Map.merge(choice, %{
        bird: bird.id,
        token: bird.token,
        heard_token: heard.hearing_token,
        heard_amp: heard.hearing_amp,
        heard_bearing: heard.hearing_bearing
      })

    {bird, row}
  end

  defp uniform(bird, actions) do
    {i, rng} = :rand.uniform_s(length(actions), bird.rng)
    {Enum.at(actions, i - 1), rng}
  end

  defp choose(%{agent: nil} = bird, obs) do
    heard = obs.channels

    {action, rng} =
      cond do
        bird.arm == :follower and heard.hearing_token == bird.token ->
          {:"move_#{heard.hearing_bearing}", bird.rng}

        bird.arm == :answerer and heard.hearing_amp != :silence ->
          {u, rng} = :rand.uniform_s(bird.rng)
          if u < 0.5, do: {:sing_t1, rng}, else: uniform(%{bird | rng: rng}, @six -- [:sing_t1])

        true ->
          uniform(bird, @six)
      end

    {%{bird | rng: rng},
     %{chosen: action, probabilities: nil, mine: nil, sang_belief: nil, due: nil}}
  end

  defp choose(bird, obs) do
    {a1, []} = ActiveInferenceAgent.cmd(bird.agent, {Perceive, %{observation: obs}})
    # Read after Perceive: the belief the bird holds before it plans.
    beliefs =
      case a1.state.bundle.dims do
        %{states: _} -> MeadowSong.marginals(a1.state.bundle, a1.state.marginal_state_belief)
        _ -> %{mine: nil, sang: nil, due: nil}
      end

    {a2, []} = ActiveInferenceAgent.cmd(a1, Plan)
    {a3, directives} = ActiveInferenceAgent.cmd(a2, Act)

    %Directive.Emit{signal: %{data: %{action: action}}} =
      Enum.find(directives, &match?(%Directive.Emit{}, &1))

    probabilities =
      a3.state.bundle.policies
      |> Enum.zip(a3.state.policy_posterior)
      |> Enum.reduce(%{}, fn {[first | _], p}, acc -> Map.update(acc, first, p, &(&1 + p)) end)

    {%{bird | agent: a3},
     %{
       chosen: action,
       probabilities: probabilities,
       mine: beliefs.mine,
       sang_belief: beliefs.sang,
       due: beliefs.due
     }}
  end

  # -- The trace ---------------------------------------------------------------------

  defp csv_line(tier, arm, seed, row) do
    {col, r} = row.position
    sing = :"sing_#{row.token}"

    p = fn action ->
      if row.probabilities, do: Float.to_string(Map.fetch!(row.probabilities, action)), else: ""
    end

    f = fn x -> if x == nil, do: "", else: Float.to_string(x) end
    bit = fn x -> if x, do: "1", else: "0" end

    [
      Enum.join(
        [
          tier,
          arm,
          seed,
          row.tick,
          row.bird,
          row.token,
          col,
          r,
          row.distance,
          row.action,
          bit.(row.blocked),
          bit.(row.sang)
        ] ++
          [row.heard_token, row.heard_amp, row.heard_bearing] ++
          Enum.map([:stay, :move_north, :move_south, :move_east, :move_west, sing], p) ++
          [f.(row.mine), f.(row.sang_belief), f.(row.due)],
        ","
      ),
      "\n"
    ]
  end

  defp read_trace(dir) do
    for file <-
          dir |> File.ls!() |> Enum.filter(&String.starts_with?(&1, "trace_")) |> Enum.sort(),
        [header | lines] =
          dir |> Path.join(file) |> File.read!() |> String.split("\n", trim: true),
        true = header == Enum.join(@columns, ","),
        line <- lines do
      v = @columns |> Enum.zip(String.split(line, ",")) |> Map.new()
      num = fn key -> if v[key] == "", do: nil, else: String.to_float(v[key]) end
      atom = &String.to_atom(v[&1])

      %{
        tier: atom.("tier"),
        arm: atom.("arm"),
        seed: String.to_integer(v["seed"]),
        tick: String.to_integer(v["tick"]),
        bird: v["bird"],
        token: atom.("token"),
        distance: String.to_integer(v["distance"]),
        action: atom.("action"),
        sang: v["sang"] == "1",
        heard_token: atom.("heard_token"),
        heard_amp: atom.("heard_amp"),
        heard_bearing: atom.("heard_bearing"),
        probabilities:
          if(v["p_stay"] == "",
            do: nil,
            else: %{
              stay: num.("p_stay"),
              north: num.("p_north"),
              south: num.("p_south"),
              east: num.("p_east"),
              west: num.("p_west"),
              sing: num.("p_sing")
            }
          ),
        mine: num.("p_mine")
      }
    end
  end

  # -- Freeze --------------------------------------------------------------------------

  defp sha(body),
    do: :sha256 |> :crypto.hash(String.replace(body, "\r", "")) |> Base.encode16(case: :lower)

  defp hashes, do: Map.new(@frozen, &{&1, sha(File.read!(Path.join(@root, &1)))})

  defp git(args) do
    case System.cmd("git", args, cd: @root, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      {out, _} -> "git failed: " <> String.trim(out)
    end
  end

  defp receipt do
    lines = for {file, hash} <- Enum.sort(hashes()), do: "#{hash}  #{file}"

    Enum.join(
      [
        "time (UTC): #{DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()}",
        "base commit: #{git(["rev-parse", "HEAD"])}",
        "elixir #{System.version()}, otp #{System.otp_release()}, schedulers #{System.schedulers_online()}",
        "git status --porcelain:",
        git(["status", "--porcelain"]),
        "sha256 (carriage returns removed):"
      ] ++ lines,
      "\n"
    ) <> "\n"
  end

  # The first block writes the receipt; every later block must find the same hashes.
  defp freeze!(dir) do
    path = Path.join(dir, "freeze.txt")
    unless File.exists?(path), do: File.write!(path, receipt())
    IO.puts(File.read!(path))
    check_freeze!(dir)
  end

  defp check_freeze!(dir) do
    frozen = dir |> Path.join("freeze.txt") |> File.read!()

    for {file, hash} <- hashes() do
      assert frozen =~ "#{hash}  #{file}", "#{file} changed since the freeze"
    end

    :ok
  end

  # -- Measures and report -------------------------------------------------------------

  defp analyse(dir, scale, verdict?) do
    rows = read_trace(dir)
    by_run = Enum.group_by(rows, &{&1.tier, &1.arm, &1.seed})

    # Refuse until every run of both tiers is there, whole.
    for tier <- [:complex, :resonant], {arm, seed} <- runs(tier, scale, nil) do
      got = by_run |> Map.get({tier, arm, seed}, []) |> length()

      assert got == 2 * ticks(tier, scale),
             "#{tier} #{arm} #{seed}: #{got} rows; not every block is there"
    end

    assert length(rows) ==
             Enum.sum(
               for tier <- [:complex, :resonant],
                   do: 2 * ticks(tier, scale) * length(runs(tier, scale, nil))
             )

    if scale == "full", do: check_freeze!(dir)

    arm = fn tier, arm ->
      for {{^tier, ^arm, seed}, run_rows} <- by_run,
          into: %{},
          do: {seed, Enum.sort_by(run_rows, &{&1.tick, &1.bird})}
    end

    IO.puts("\nSong experiment, #{scale}: #{length(rows)} rows from #{dir}")
    complex = complex_report(arm)
    resonant = resonant_report(arm, scale)

    if verdict? do
      tests = Analysis.holm(Map.merge(complex.tests, resonant.tests))

      for name <- [:c1, :c2, :s1, :s2, :s3, :s4, :u1], g = tests[name] do
        IO.puts(
          "  test #{name}: mean=#{r4(g.mean)} p=#{Float.round(g.p, 5)} holm=#{Float.round(g.holm, 5)} pass=#{g.pass} upper95=#{r4(g.upper)}#{if g.noted, do: " (passes only before correction)", else: ""}"
        )
      end

      IO.puts(
        "\n  COMPLEX SENTENCES:\n  " <>
          Enum.join(
            Analysis.complex_sentences(
              Map.merge(complex.gates, Map.take(tests, [:c1, :c2])),
              complex.fig
            ),
            "\n  "
          )
      )

      IO.puts(
        "\n  RESONANT SENTENCES:\n  " <>
          Enum.join(
            Analysis.resonant_sentences(
              Map.merge(resonant.gates, Map.take(tests, [:s1, :s2, :s3, :s4, :u1])),
              resonant.fig
            ),
            "\n  "
          )
      )
    else
      IO.puts("  (no verdict: only the full scale with the models under test gives one)")
    end
  end

  defp r4(x) when is_number(x), do: Float.round(x * 1.0, 4)
  defp r4(x), do: x

  defp distances(rows), do: for(%{bird: "a"} = row <- rows, do: row.distance)

  defp paired(a, b, f),
    do:
      for(
        {seed, rows} <- Enum.sort(a),
        Map.has_key?(b, seed),
        do: f.(rows) - f.(Map.fetch!(b, seed))
      )

  defp share(_n, 0), do: 0.0
  defp share(n, of), do: n / of

  # toward / away / the two sideways moves / stay / sing, as taken.
  # After silence there is no bearing: every move then counts as sideways.
  defp move_kind(%{action: action, heard_bearing: bearing}) do
    cond do
      action == :stay -> :stay
      action not in @moves -> :sing
      bearing == :none -> :side_b
      action == :"move_#{bearing}" -> :toward
      action == :"move_#{@opposite[bearing]}" -> :away
      action == :"move_#{hd(@sideways[bearing])}" -> :side_a
      true -> :side_b
    end
  end

  defp kinds(events) do
    counts = Enum.frequencies_by(events, &move_kind/1)
    n = length(events)
    get = fn k -> share(Map.get(counts, k, 0), n) end

    %{
      n: n,
      toward: get.(:toward),
      away: get.(:away),
      sideways: get.(:side_a) + get.(:side_b),
      stay: get.(:stay),
      sing: get.(:sing),
      hold: get.(:stay) + get.(:sing),
      toward_is_top?:
        n > 0 and Enum.all?([:away, :side_a, :side_b, :stay, :sing], &(get.(:toward) > get.(&1))),
      sing_is_top?:
        n > 0 and Enum.all?([:toward, :away, :side_a, :side_b, :stay], &(get.(:sing) > get.(&1)))
    }
  end

  defp complex_report(arm) do
    [same, different, walk, follower] =
      Enum.map([:same, :different, :random_walk, :follower], &arm.(:complex, &1))

    m1 = fn rows -> Analysis.mean(distances(rows)) end
    late = fn rows -> rows |> distances() |> Enum.drop(80) |> Analysis.mean() end
    all = fn runs -> runs |> Map.values() |> List.flatten() end
    column = fn runs, f -> for {_seed, rows} <- Enum.sort(runs), do: f.(rows) end

    # K: P(kind is the true one) after Perceive at the last tick, over birds that heard a song.
    k = fn runs, true_is_mine? ->
      values =
        for {_seed, rows} <- runs,
            {_bird, own} <- Enum.group_by(rows, & &1.bird),
            Enum.any?(own, &(&1.heard_amp != :silence)) do
          case List.last(own).mine do
            nil -> nil
            mine -> if true_is_mine?, do: mine, else: 1.0 - mine
          end
        end

      %{
        mean: if(values == [] or nil in values, do: nil, else: Analysis.mean(values)),
        birds: length(values),
        of: 2 * map_size(runs)
      }
    end

    k_same = k.(same, true)
    k_different = k.(different, false)

    song? = fn row, own? ->
      row.heard_amp in [:soft, :medium] and row.heard_token == row.token == own?
    end

    pref = kinds(Enum.filter(all.(same), &song?.(&1, true)))
    diff = kinds(Enum.filter(all.(different), &song?.(&1, false)))

    # Lean on the tick a bird hears its first song of the run, when that song is soft or medium.
    lean = fn runs ->
      values =
        for {_seed, rows} <- runs,
            {_bird, own} <- Enum.group_by(rows, & &1.bird),
            first = Enum.find(own, &(&1.heard_amp != :silence)),
            first != nil and first.heard_amp in [:soft, :medium] and first.probabilities != nil do
          first.probabilities[first.heard_bearing] -
            first.probabilities[@opposite[first.heard_bearing]]
        end

      %{mean: Analysis.mean(values), n: length(values)}
    end

    lean_pref = lean.(same)
    lean_diff = lean.(different)
    valid = Analysis.gate(paired(walk, follower, m1))

    tests = %{
      c1: Analysis.gate(paired(different, same, m1)),
      c2: Analysis.gate(paired(walk, same, m1))
    }

    c3_pass =
      is_number(k_same.mean) and is_number(k_different.mean) and k_same.mean >= 0.9 and
        k_different.mean >= 0.9

    for {name, runs} <- [same: same, different: different, random_walk: walk, follower: follower] do
      IO.puts(
        "  complex #{name}: M1=#{r4(Analysis.mean(column.(runs, m1)))} ticks81-120=#{r4(Analysis.mean(column.(runs, late)))} runs=#{map_size(runs)}"
      )
    end

    IO.puts(
      "  complex valid (random_walk - follower): mean=#{r4(valid.mean)} p=#{Float.round(valid.p, 5)} pass=#{valid.pass} at_least_1_tile=#{valid.large}"
    )

    IO.puts(
      "  complex K same=#{r4(k_same.mean)} (#{k_same.birds} of #{k_same.of} birds heard a song) different=#{r4(k_different.mean)} (#{k_different.birds} of #{k_different.of}); C3 pass=#{c3_pass}"
    )

    IO.puts(
      "  complex after the song it prefers, soft or medium (same, #{pref.n} ticks): toward=#{r4(pref.toward)} hold=#{r4(pref.hold)} sideways=#{r4(pref.sideways)} away=#{r4(pref.away)} stay=#{r4(pref.stay)} sing=#{r4(pref.sing)}"
    )

    IO.puts(
      "  complex after a different song, soft or medium (different, #{diff.n} ticks): toward=#{r4(diff.toward)} hold=#{r4(diff.hold)} sideways=#{r4(diff.sideways)} away=#{r4(diff.away)}"
    )

    IO.puts(
      "  complex lean at the first song: preferred=#{r4(lean_pref.mean)} (#{lean_pref.n} birds) different=#{r4(lean_diff.mean)} (#{lean_diff.n} birds)"
    )

    for {name, runs} <- [same: same, different: different, random_walk: walk, follower: follower],
        do:
          IO.puts(
            "  per-seed M1 complex #{name}: #{inspect(Enum.map(column.(runs, m1), &Float.round(&1, 3)), limit: :infinity)}"
          )

    %{
      tests: tests,
      gates: %{
        valid: valid,
        c3: %{pass: c3_pass, k_same: k_same.mean, k_different: k_different.mean}
      },
      fig: %{
        toward: pref.toward,
        hold: pref.hold,
        toward_is_top?: pref.toward_is_top?,
        lean_pref: lean_pref.mean,
        lean_diff: lean_diff.mean
      }
    }
  end

  # Per bird: the tick series the measure is defined on.
  defp bird_series(rows) do
    for {bird, own} <- Enum.group_by(rows, & &1.bird), into: %{} do
      own = Enum.sort_by(own, & &1.tick)

      {bird,
       %{
         heard: Enum.map(own, &(&1.heard_amp != :silence)),
         sings: Enum.map(own, & &1.sang),
         rows: own
       }}
    end
  end

  defp run_reply(rows) do
    replies = for {_bird, s} <- bird_series(rows), do: Analysis.reply(s.heard, s.sings)

    %{
      reply: Analysis.mean(Enum.map(replies, & &1.reply)),
      raw: Analysis.mean(Enum.map(replies, & &1.raw)),
      undefined: Enum.count(replies, &(not &1.defined?))
    }
  end

  defp resonant_report(arm, scale) do
    names = [:same, :different, :no_raise, :any_song, :flat, :answerer, :walk4]
    runs = Map.new(names, &{&1, arm.(:resonant, &1)})
    reply = fn rows -> run_reply(rows).reply end
    column = fn name -> for {_seed, rows} <- Enum.sort(runs[name]), do: reply.(rows) end
    all = fn name -> runs[name] |> Map.values() |> List.flatten() end

    stats =
      Map.new(names, fn name ->
        rows = all.(name)
        heard = Enum.filter(rows, &(&1.heard_amp != :silence))
        silent = Enum.filter(rows, &(&1.heard_amp == :silence))

        by_amp =
          for amp <- [:soft, :medium, :loud],
              into: %{},
              do:
                {amp,
                 heard
                 |> Enum.filter(&(&1.heard_amp == amp))
                 |> then(&share(Enum.count(&1, fn r -> r.sang end), length(&1)))}

        # After a bird sang at t (after a heard song, or into silence): did the partner sing at t + 1?
        followed =
          for {_seed, run_rows} <- runs[name],
              series = bird_series(run_rows),
              {bird, s} <- series,
              partner = series |> Map.delete(bird) |> Map.values() |> hd(),
              {{row, next_partner}, _} <-
                s.rows |> Enum.zip(Enum.drop(partner.sings, 1)) |> Enum.with_index(),
              row.sang do
            {row.heard_amp != :silence, next_partner}
          end

        rate = fn after_song? ->
          picked = for {^after_song?, sang} <- followed, do: sang
          %{rate: share(Enum.count(picked, & &1), length(picked)), n: length(picked)}
        end

        # Runs of consecutive ticks on which at least one bird sings; ticks on which both hold still.
        {streaks, both_hold} =
          Enum.reduce(runs[name], {[], []}, fn {_seed, run_rows}, {streaks, holds} ->
            ticks = run_rows |> Enum.group_by(& &1.tick) |> Enum.sort() |> Enum.map(&elem(&1, 1))
            sung = Enum.map(ticks, fn rs -> Enum.any?(rs, & &1.sang) end)
            lengths = sung |> Enum.chunk_by(& &1) |> Enum.filter(&hd/1) |> Enum.map(&length/1)

            hold =
              Enum.count(ticks, fn rs -> Enum.all?(rs, &(&1.action == :stay or &1.sang)) end) /
                length(ticks)

            {lengths ++ streaks, [hold | holds]}
          end)

        sorted = Enum.sort(streaks)

        {name,
         %{
           reply: Analysis.mean(column.(name)),
           raw: Analysis.mean(for {_s, rows} <- runs[name], do: run_reply(rows).raw),
           undefined: Enum.sum(for {_s, rows} <- runs[name], do: run_reply(rows).undefined),
           x: share(Enum.count(heard, & &1.sang), length(heard)),
           y: share(Enum.count(silent, & &1.sang), length(silent)),
           by_amp: by_amp,
           sing_rate: share(Enum.count(rows, & &1.sang), length(rows)),
           distance: Analysis.mean(Enum.map(rows, & &1.distance)),
           after_song: rate.(true),
           into_silence: rate.(false),
           streak_mean: Analysis.mean(streaks),
           streak_p95:
             if(sorted == [], do: 0, else: Enum.at(sorted, ceil(0.95 * length(sorted)) - 1)),
           streak_max: Enum.max(streaks, fn -> 0 end),
           both_hold: Analysis.mean(both_hold),
           runs: map_size(runs[name])
         }}
      end)

    for name <- names, s = stats[name] do
      IO.puts(
        "  resonant #{name}: Reply=#{r4(s.reply)} raw=#{r4(s.raw)} undefined_birds=#{s.undefined} P(sing|heard)=#{r4(s.x)} P(sing|silent)=#{r4(s.y)} " <>
          "by loudness soft=#{r4(s.by_amp.soft)} medium=#{r4(s.by_amp.medium)} loud=#{r4(s.by_amp.loud)} sing_rate=#{r4(s.sing_rate)} distance=#{r4(s.distance)} " <>
          "partner sang next: after a song #{r4(s.after_song.rate)} (n=#{s.after_song.n}), into silence #{r4(s.into_silence.rate)} (n=#{s.into_silence.n}) " <>
          "singing streaks mean=#{r4(s.streak_mean)} p95=#{s.streak_p95} longest=#{s.streak_max} both_hold=#{r4(s.both_hold)} runs=#{s.runs}"
      )
    end

    for name <- names,
        do:
          IO.puts(
            "  per-seed Reply resonant #{name}: #{inspect(Enum.map(column.(name), &Float.round(&1, 3)), limit: :infinity)}"
          )

    answerer = Analysis.gate(column.(:answerer))
    walk = Analysis.mean(column.(:walk4))
    valid = answerer.pass and answerer.mean >= 0.2 and abs(walk) <= 0.02

    IO.puts(
      "  resonant valid: answerer mean=#{r4(answerer.mean)} p=#{Float.round(answerer.p, 5)}; walk4 mean=#{r4(walk)}; pass=#{valid}#{if scale != "full", do: " (smoke: too few runs to mean anything)", else: ""}"
    )

    minus = fn other -> paired(runs.same, runs[other], reply) end

    own = fn name, own? ->
      kinds(
        Enum.filter(
          all.(name),
          &(&1.heard_amp != :silence and &1.heard_token == &1.token == own?)
        )
      )
    end

    after_pref = own.(:same, true)
    after_other = own.(:different, false)
    silent = kinds(Enum.filter(all.(:same), &(&1.heard_amp == :silence)))

    IO.puts(
      "  resonant same, after the song it prefers (#{after_pref.n} ticks): sing=#{r4(after_pref.sing)} stay=#{r4(after_pref.stay)} toward=#{r4(after_pref.toward)} away=#{r4(after_pref.away)} sideways=#{r4(after_pref.sideways)}"
    )

    IO.puts(
      "  resonant different, after a different song (#{after_other.n} ticks): sing=#{r4(after_other.sing)} stay=#{r4(after_other.stay)} toward=#{r4(after_other.toward)} away=#{r4(after_other.away)} sideways=#{r4(after_other.sideways)}"
    )

    IO.puts(
      "  resonant same, after silence (#{silent.n} ticks): sing=#{r4(silent.sing)} stay=#{r4(silent.stay)}"
    )

    %{
      tests: %{
        s1: Analysis.gate(column.(:same)),
        s2: Analysis.gate(minus.(:no_raise)),
        s3: Analysis.gate(minus.(:different)),
        s4: Analysis.gate(minus.(:flat)),
        u1: Analysis.gate(minus.(:any_song))
      },
      gates: %{valid: %{pass: valid}},
      fig: %{
        a: stats.same.after_song.rate,
        b: stats.same.into_silence.rate,
        x: stats.same.x,
        y: stats.same.y,
        xz: stats.flat.x,
        yz: stats.flat.y,
        xu: stats.any_song.x,
        yu: stats.any_song.y,
        sing: after_pref.sing,
        sing_is_top?: after_pref.sing_is_top?,
        toward: after_pref.toward,
        toward_other: after_other.toward,
        tie_silent: silent.sing - silent.stay,
        tie_other: after_other.sing - after_other.stay
      }
    }
  end
end
