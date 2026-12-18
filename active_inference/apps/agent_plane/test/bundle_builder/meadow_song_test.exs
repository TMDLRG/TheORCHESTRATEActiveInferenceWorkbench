defmodule AgentPlane.BundleBuilder.MeadowSongTest do
  @moduledoc """
  ComplexBird and ResonantBird: structure, and the single-decision gates R0 to R9
  fixed in `docs/decisions/bird-meadow-complex-resonant.md`, section 3, before
  this code existed. Thresholds are the packet's; none was set from this code's
  output.

  Test histories. Complex: one observation from a fresh bird on the 8x8 meadow.
  Resonant: silence, then `:stay`, then one observation, on the 4x4 meadow
  (`d_max` 7). "Flat C" is the same bird with preference strength 0; "Other" is
  the same place and loudness in one of the three other songs.

  No test here runs a bird with a partner: every decision is taken on a scripted
  observation. `MEADOW_SONG_REPORT=<file>` writes the measured figures.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.{ActiveInferenceAgent, BundleValidator}
  alias AgentPlane.Actions.{Perceive, Plan, SwapContext}
  alias AgentPlane.BundleBuilder.{Meadow, MeadowOffset, MeadowSong}
  alias AgentPlane.MeadowHeardObsAdapter, as: Heard
  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorldPlane.Worlds.BirdMeadow.HearingModel

  @moduletag timeout: 3_600_000

  @blanket Blanket.meadow_default()
  @tokens [:t1, :t2, :t3, :t4]
  @bearings [:north, :east, :south, :west]
  @opposite %{north: :south, south: :north, east: :west, west: :east}
  @silence {:silence, :none, :none}
  @complex_opts [width: 8, height: 8, d_max: 5]
  @resonant_opts [width: 4, height: 4, d_max: 7]

  # -- Running one decision ----------------------------------------------------

  defp packet(t, {amp, token, bearing}) do
    ObservationPacket.new(%{
      t: t,
      channels: %{
        wall_sig: :open,
        hearing_amp: amp,
        hearing_token: token,
        hearing_bearing: bearing,
        self_sang_token: :none
      },
      world_run_id: "meadow-song",
      terminal?: false,
      blanket: @blanket
    })
  end

  defp tick(agent, t, heard) do
    {perceived, []} =
      ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: packet(t, heard)}})

    {planned, []} = ActiveInferenceAgent.cmd(perceived, Plan)
    planned
  end

  defp fresh(bundle), do: ActiveInferenceAgent.fresh("bird", bundle, @blanket)

  # Resonant's history: silence, then `:stay`. At the start no song has been sung,
  # so a song on the very first tick could only be explained by the leak.
  defp primed(bundle) do
    agent = tick(fresh(bundle), 0, @silence)
    %{agent | state: %{agent.state | last_action: :stay}}
  end

  defp read(agent) do
    bundle = agent.state.bundle
    policies = Enum.zip(bundle.policies, agent.state.policy_posterior)

    first =
      Enum.reduce(policies, %{}, fn {[action | _], p}, acc ->
        Map.update(acc, action, p, &(&1 + p))
      end)

    sing = Enum.find(bundle.actions, &String.starts_with?(Atom.to_string(&1), "sing_"))

    %{
      policies: Map.new(policies),
      first: first,
      stay: first.stay,
      sing: Map.fetch!(first, sing),
      # A ConvergentBird (used as the reference in R8) has no such beliefs.
      marginals:
        if(Map.has_key?(bundle.dims, :states),
          do: MeadowSong.marginals(bundle, agent.state.marginal_state_belief)
        )
    }
  end

  defp decide_all(jobs) do
    jobs
    |> Task.async_stream(
      fn {key, agent, t, heard} -> {key, read(tick(agent, t, heard))} end,
      max_concurrency: System.schedulers_online(),
      timeout: :infinity,
      ordered: false
    )
    |> Map.new(fn {:ok, pair} -> pair end)
  end

  defp toward(result, bearing), do: Map.fetch!(result.first, :"move_#{bearing}")
  defp away(result, bearing), do: toward(result, Map.fetch!(@opposite, bearing))

  defp toward_given_move(result, bearing),
    do: toward(result, bearing) / (1.0 - result.stay - result.sing)

  # {hold, north, south, east, west} by first action.
  defp five(result) do
    [result.stay + result.sing | Enum.map([:north, :south, :east, :west], &toward(result, &1))]
  end

  defp tv(a, b), do: 0.5 * Enum.sum(Enum.zip_with(five(a), five(b), &abs(&1 - &2)))

  defp others(pref), do: @tokens -- [pref]

  # Every R4 history's observation for a bird that prefers `pref`.
  defp r4_histories(pref) do
    own = for amp <- [:medium, :soft], b <- @bearings, do: {amp, pref, b}
    other = for amp <- [:medium, :soft], o <- others(pref), b <- @bearings, do: {amp, o, b}
    own ++ other ++ [@silence]
  end

  # -- The decisions, computed once ---------------------------------------------

  setup_all do
    complex_jobs =
      for pref <- @tokens, variant <- [:normal, :flat], reduce: [] do
        acc ->
          strength = if variant == :flat, do: 0.0, else: 4.0

          agent =
            fresh(
              Meadow.complex(
                @complex_opts ++ [preferred_token: pref, preference_strength: strength]
              )
            )

          heard =
            case variant do
              :normal ->
                for(amp <- [:soft, :medium, :loud], b <- @bearings, do: {amp, pref, b}) ++
                  for(amp <- [:soft, :medium], o <- others(pref), b <- @bearings, do: {amp, o, b})

              :flat ->
                for token <- @tokens, b <- @bearings, do: {:medium, token, b}
            end

          acc ++ for(h <- heard, do: {{:complex, variant, pref, h}, agent, 0, h})
      end

    resonant_jobs =
      for pref <- @tokens, variant <- [:normal, :flat, :no_raise, :one_step], reduce: [] do
        acc ->
          base = @resonant_opts ++ [preferred_token: pref]

          bundle =
            case variant do
              :normal ->
                Meadow.resonant(base)

              :flat ->
                Meadow.resonant(base ++ [preference_strength: 0.0])

              :no_raise ->
                Meadow.resonant(base ++ [p_answer: MeadowOffset.constants().p_sing])

              :one_step ->
                bundle = Meadow.resonant(base)
                %{bundle | policies: Meadow.enumerate_policies(bundle.actions, 1), horizon: 1}
            end

          heard =
            case variant do
              :normal ->
                r4_histories(pref) ++ for(b <- @bearings, do: {:loud, pref, b})

              :flat ->
                for(
                  amp <- [:medium, :soft],
                  token <- @tokens,
                  b <- @bearings,
                  do: {amp, token, b}
                )

              _ ->
                r4_histories(pref)
            end

          agent = primed(bundle)
          acc ++ for(h <- Enum.uniq(heard), do: {{:resonant, variant, pref, h}, agent, 1, h})
      end

    results = decide_all(complex_jobs ++ resonant_jobs)
    report(results)
    {:ok, results: results}
  end

  # -- Structure ----------------------------------------------------------------

  test "ComplexBird: shapes, distributions, one song, a runnable bundle" do
    bundle = Meadow.complex(width: 4, height: 4, d_max: 7, preferred_token: :t3)
    n = 2 * (7 * 7 - 1)

    assert bundle.dims.n_states == n
    assert bundle.dims.tier == :complex
    assert bundle.dims.states == MeadowSong.states(:complex, 4, 4)
    assert hd(bundle.dims.states) == {-3, -3, :mine}
    assert Enum.at(bundle.dims.states, 1) == {-3, -3, :other}
    assert length(MeadowSong.states(:complex, 8, 8)) == 448

    assert bundle.actions == [:stay, :move_north, :move_south, :move_east, :move_west, :sing_t3]
    assert bundle.b.sing_t3 == bundle.b.stay
    assert length(bundle.policies) == 6 and bundle.horizon == 1
    assert bundle.e == nil
    assert bundle.softmax_temperature == 1.0
    assert bundle.obs_adapter == Heard
    refute Map.has_key?(bundle, :resonant_meta)

    assert_stochastic(bundle, n)
    assert BundleValidator.validate_runnable(bundle) == :ok
  end

  test "ResonantBird: shapes, distributions, two-step plans, a runnable bundle" do
    bundle = Meadow.resonant(@resonant_opts ++ [preferred_token: :t2])
    n = 6 * (7 * 7 - 1)

    assert bundle.dims.n_states == n and n == 288
    assert bundle.dims.tier == :resonant
    assert bundle.dims.states == MeadowSong.states(:resonant, 4, 4)

    assert Enum.take(bundle.dims.states, 6) == [
             {-3, -3, :mine, false, false},
             {-3, -3, :mine, false, true},
             {-3, -3, :mine, true, false},
             {-3, -3, :mine, true, true},
             {-3, -3, :other, false, false},
             {-3, -3, :other, true, false}
           ]

    assert length(MeadowSong.states(:resonant, 8, 8)) == 1344
    assert bundle.actions == [:stay, :move_north, :move_south, :move_east, :move_west, :sing_t2]
    assert length(bundle.policies) == 36 and bundle.horizon == 2
    assert bundle.e == nil
    assert bundle.softmax_temperature == 1.0
    assert bundle.meadow_meta.p_answer == 0.5 and bundle.meadow_meta.answer_needs_song
    # With this key the episode would overwrite C with a 1000-long vector.
    refute Map.has_key?(bundle, :resonant_meta)

    assert_stochastic(bundle, n)
    assert BundleValidator.validate_runnable(bundle) == :ok

    # At the start nobody has sung and no raised rate applies.
    for {{_, _, kind, sang, due}, p} <- Enum.zip(bundle.dims.states, bundle.d) do
      if sang or due, do: assert(p == 0.0), else: assert(p > 0.0)
      _ = kind
    end

    assert_in_delta MeadowSong.marginals(bundle, bundle.d).mine, 0.25, 1.0e-12
  end

  test "marginals read kind, sang and due off a belief" do
    complex = Meadow.complex(width: 4, height: 4, preferred_token: :t1)
    assert %{sang: nil, due: nil, mine: mine} = MeadowSong.marginals(complex, complex.d)
    assert_in_delta mine, 0.25, 1.0e-12

    resonant = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])
    at = Enum.find_index(resonant.dims.states, &(&1 == {2, 0, :mine, true, true}))
    point = M.one_hot(resonant.dims.n_states, at)
    assert MeadowSong.marginals(resonant, point) == %{mine: 1.0, sang: 1.0, due: 1.0}
  end

  test "the control-arm options are checked" do
    base = @resonant_opts ++ [preferred_token: :t1]
    assert_raise ArgumentError, ~r/p_answer/, fn -> Meadow.resonant(base ++ [p_answer: 1.5]) end

    assert_raise ArgumentError, ~r/answer_needs_song/, fn ->
      Meadow.resonant(base ++ [answer_needs_song: :yes])
    end

    assert_raise ArgumentError, ~r/preferred_token/, fn ->
      Meadow.complex(width: 4, height: 4, preferred_token: :t9)
    end
  end

  defp assert_stochastic(bundle, n) do
    assert length(bundle.a) == 49 and length(hd(bundle.a)) == n
    for column <- M.transpose(bundle.a), do: assert_in_delta(Enum.sum(column), 1.0, 1.0e-9)

    for {_action, matrix} <- bundle.b do
      assert length(matrix) == n
      for column <- M.transpose(matrix), do: assert_in_delta(Enum.sum(column), 1.0, 1.0e-9)
    end

    assert_in_delta Enum.sum(bundle.d), 1.0, 1.0e-9
    assert_in_delta bundle.c |> Enum.map(&:math.exp/1) |> Enum.sum(), 1.0, 1.0e-9
  end

  # -- R0 to R5b: what a bird does after one observation -------------------------

  test "R0: a song observation moves Resonant's belief about the partner's song off 1/4", %{
    results: r
  } do
    for pref <- @tokens, {amp, token, _} = h <- r4_histories(pref), amp != :silence do
      mine = r[{:resonant, :normal, pref, h}].marginals.mine

      if token == pref,
        do: assert(mine - 0.25 > 0.1, "#{inspect(h)}: #{mine}"),
        else: assert(0.25 - mine > 0.1, "#{inspect(h)}: #{mine}")
    end

    # Silence says nothing about which song the partner sings.
    for pref <- @tokens do
      assert_in_delta r[{:resonant, :normal, pref, @silence}].marginals.mine, 0.25, 1.0e-9
    end
  end

  for tier <- [:complex, :resonant] do
    test "R1 (#{tier}): after a medium t1 song, a t1 bird and a t4 bird act differently, and more so than with flat C",
         %{results: r} do
      tier = unquote(tier)

      for b <- @bearings do
        h = {:medium, :t1, b}
        with_c = tv(r[{tier, :normal, :t1, h}], r[{tier, :normal, :t4, h}])
        flat = tv(r[{tier, :flat, :t1, h}], r[{tier, :flat, :t4, h}])

        assert with_c > 0.02, "#{tier} #{b}: TV #{with_c}"
        assert with_c - flat >= 0.02, "#{tier} #{b}: TV #{with_c}, flat C #{flat}"
      end
    end
  end

  test "R2 (Complex): after the song it prefers it steps toward the partner, more than after a different song",
       %{results: r} do
    for pref <- @tokens, amp <- [:soft, :medium], b <- @bearings do
      own = r[{:complex, :normal, pref, {amp, pref, b}}]
      assert toward(own, b) - away(own, b) >= 0.02, "#{pref} #{amp} #{b}"

      for o <- others(pref) do
        other = r[{:complex, :normal, pref, {amp, o, b}}]

        assert toward(own, b) - toward(other, b) >= 0.02,
               "#{pref} #{amp} #{b}: own #{toward(own, b)}, #{o} #{toward(other, b)}"
      end
    end
  end

  test "R2 (Resonant): when it moves after the song it prefers, it more often moves toward the partner",
       %{results: r} do
    for pref <- @tokens, b <- @bearings do
      own = toward_given_move(r[{:resonant, :normal, pref, {:medium, pref, b}}], b)
      flat = toward_given_move(r[{:resonant, :flat, pref, {:medium, pref, b}}], b)
      assert own - flat >= 0.02, "#{pref} #{b}: #{own}, flat C #{flat}"

      for o <- others(pref) do
        other = toward_given_move(r[{:resonant, :normal, pref, {:medium, o, b}}], b)
        assert own - other >= 0.02, "#{pref} #{b}: #{own}, after #{o} #{other}"
      end
    end
  end

  for tier <- [:complex, :resonant] do
    test "R3 (#{tier}): one medium song settles the belief about which song the partner sings",
         %{results: r} do
      tier = unquote(tier)

      for pref <- @tokens, b <- @bearings do
        assert r[{tier, :normal, pref, {:medium, pref, b}}].marginals.mine > 0.9

        for o <- others(pref) do
          assert r[{tier, :normal, pref, {:medium, o, b}}].marginals.mine < 0.1
        end
      end
    end
  end

  test "R4: Resonant sings more than it stays put only right after the song it prefers", %{
    results: r
  } do
    for pref <- @tokens, {amp, token, _} = h <- r4_histories(pref) do
      got = r[{:resonant, :normal, pref, h}]
      gap = got.sing - got.stay

      cond do
        token == pref ->
          flat = r[{:resonant, :flat, pref, h}]
          assert gap >= 0.05, "#{inspect(h)}: #{gap}"

          assert gap - (flat.sing - flat.stay) >= 0.05,
                 "#{inspect(h)}: #{gap}, flat C #{flat.sing - flat.stay}"

        true ->
          assert abs(gap) < 0.02, "#{pref} after #{inspect(h)} (#{amp}): #{gap}"
      end
    end
  end

  test "R5: with no raised rate, singing is exactly as likely as staying put", %{results: r} do
    for pref <- @tokens, h <- r4_histories(pref) do
      got = r[{:resonant, :no_raise, pref, h}]
      assert_in_delta got.sing, got.stay, 1.0e-12, "#{pref} #{inspect(h)}"
    end
  end

  test "R5b: a one-step plan cannot contain the partner's next song", %{results: r} do
    for pref <- @tokens, h <- r4_histories(pref) do
      got = r[{:resonant, :one_step, pref, h}]
      assert_in_delta got.sing, got.stay, 1.0e-12, "#{pref} #{inspect(h)}"
    end
  end

  # -- R6: clones (a ship gate) ---------------------------------------------------

  defp with_clone(bundle, of, depth) do
    actions = bundle.actions ++ [:clone]

    %{
      bundle
      | actions: actions,
        b: Map.put(bundle.b, :clone, Map.fetch!(bundle.b, of)),
        policies: Meadow.enumerate_policies(actions, depth)
    }
  end

  test "R6 (Complex): a clone of :stay leaves every ratio between the other actions" do
    bundle = Meadow.complex(@complex_opts ++ [preferred_token: :t1])
    assert bundle.e == nil

    for h <- [{:medium, :t1, :east}, {:soft, :t3, :north}] do
      plain = read(tick(fresh(bundle), 0, h)).first
      cloned = read(tick(fresh(with_clone(bundle, :stay, 1)), 0, h)).first

      assert_in_delta cloned.clone, cloned.stay, 1.0e-15

      for a <- bundle.actions, b <- bundle.actions do
        assert_in_delta cloned[a] / cloned[b], plain[a] / plain[b], 1.0e-12
      end
    end
  end

  test "R6 (Resonant): clones of :stay and of the song change nothing between the other plans" do
    bundle = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])
    assert bundle.e == nil
    plain_agent = primed(bundle)
    stay_agent = primed(with_clone(bundle, :stay, 2))
    song_agent = primed(with_clone(bundle, :sing_t1, 2))
    histories = r4_histories(:t1)

    jobs =
      for h <- histories,
          {name, agent} <- [plain: plain_agent, stay: stay_agent, song: song_agent],
          do: {{name, h}, agent, 1, h}

    got = decide_all(jobs)

    for h <- histories do
      plain = got[{:plain, h}].policies
      reference = [:stay, :stay]

      # Plans that do not use the clone keep their ratios.
      cloned = got[{:stay, h}].policies

      for {policy, p} <- plain do
        assert_in_delta cloned[policy] / cloned[reference], p / plain[reference], 1.0e-12
      end

      # A plan that uses the song's clone is the plan with the song in its place.
      cloned = got[{:song, h}].policies

      for {policy, p} <- cloned, :clone in policy do
        twin = Enum.map(policy, &if(&1 == :clone, do: :sing_t1, else: &1))
        assert_in_delta p, cloned[twin], 1.0e-12, "#{inspect(h)} #{inspect(policy)}"
      end
    end
  end

  # -- R7: physics ----------------------------------------------------------------

  test "R7: what a partner sounds like is what the world's HearingModel says, on 4x4 and 8x8" do
    for {w, h} <- [{4, 4}, {8, 8}],
        d_max <- [5, 7],
        {dx, dy} = offset <- MeadowOffset.offset_states(w, h) do
      amp = HearingModel.bin_amp(HearingModel.attenuate(abs(dx) + abs(dy), d_max))
      assert MeadowOffset.cell(offset, d_max) == {amp, HearingModel.bearing_of(offset, {0, 0})}
    end

    # And A puts the songs where that says: Complex on both meadows, Resonant on 4x4.
    for {w, d_max} <- [{4, 7}, {8, 5}] do
      bundle = Meadow.complex(width: w, height: w, d_max: d_max, preferred_token: :t1)

      for {{dx, dy, kind}, i} <- Enum.with_index(bundle.dims.states) do
        {amp, bearing} = MeadowOffset.cell({dx, dy}, d_max)
        column = Enum.map(bundle.a, &Enum.at(&1, i))
        song = if kind == :mine, do: :t1, else: :t2
        wrong = if kind == :mine, do: :t2, else: :t1

        if amp == :silence do
          assert Enum.at(column, Heard.obs_index(:silence, :none, :none)) > 0.98
        else
          expected = if kind == :mine, do: 1 / 6, else: 1 / 18

          assert_in_delta Enum.at(column, Heard.obs_index(amp, song, bearing)),
                          0.99 * expected + 0.01 / 49,
                          1.0e-12

          assert_in_delta Enum.at(column, Heard.obs_index(amp, wrong, bearing)),
                          0.01 / 49,
                          1.0e-12
        end
      end
    end

    bundle = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])

    for {{dx, dy, kind, sang, _due}, i} <- Enum.with_index(bundle.dims.states) do
      {amp, bearing} = MeadowOffset.cell({dx, dy}, 7)
      column = Enum.map(bundle.a, &Enum.at(&1, i))

      if sang and amp != :silence do
        {song, p} = if kind == :mine, do: {:t1, 1.0}, else: {:t3, 1 / 3}

        assert_in_delta Enum.at(column, Heard.obs_index(amp, song, bearing)),
                        0.99 * p + 0.01 / 49,
                        1.0e-12
      else
        assert_in_delta Enum.at(column, Heard.obs_index(:silence, :none, :none)),
                        0.99 + 0.01 / 49,
                        1.0e-12
      end
    end
  end

  test "R7: with the partner's song known to be the preferred one, ComplexBird's A and B are ConvergentBird's" do
    for {w, d_max} <- [{4, 7}, {8, 5}] do
      opts = [width: w, height: w, d_max: d_max, preferred_token: :t2]
      complex = Meadow.complex(opts)
      convergent = Meadow.convergent(opts)
      mine = for {{_, _, :mine}, i} <- Enum.with_index(complex.dims.states), do: i
      other = for {{_, _, :other}, i} <- Enum.with_index(complex.dims.states), do: i
      pick = fn row, idx -> idx |> Enum.map(&elem(row, &1)) end

      for {row, base} <- Enum.zip(complex.a, convergent.a) do
        assert pick.(List.to_tuple(row), mine) == base
      end

      for action <- complex.actions do
        rows = Enum.map(complex.b[action], &List.to_tuple/1)

        for {i, base} <- Enum.zip(mine, convergent.b[action]) do
          assert pick.(Enum.at(rows, i), mine) == base
          assert Enum.all?(pick.(Enum.at(rows, i), other), &(&1 == 0.0))
        end
      end

      assert complex.c == convergent.c
    end
  end

  test "R7: with no raised rate, Resonant's partner moves as ConvergentBird's does" do
    opts = @resonant_opts ++ [preferred_token: :t1]
    resonant = Meadow.resonant(opts ++ [p_answer: MeadowOffset.constants().p_sing])
    convergent = Meadow.convergent(opts)
    states = resonant.dims.states
    offsets = MeadowOffset.offset_states(4, 4)
    offset_index = offsets |> Enum.with_index() |> Map.new()

    for action <- resonant.actions do
      base = convergent.b[action]

      # Sum over (sang', due') for each next offset: the offset's own transition.
      summed =
        resonant.b[action]
        |> Enum.zip(states)
        |> Enum.group_by(fn {_row, {dx, dy, _, _, _}} -> offset_index[{dx, dy}] end, &elem(&1, 0))
        |> Map.new(fn {next, rows} -> {next, Enum.zip_with(rows, &Enum.sum/1)} end)

      for {{dx, dy, _kind, _sang, _due}, s} <- Enum.with_index(states), {next, row} <- summed do
        from = offset_index[{dx, dy}]
        # Mass that keeps the kind is all of it, so the column sum over kinds is the offset's.
        assert_in_delta Enum.at(row, s), base |> Enum.at(next) |> Enum.at(from), 1.0e-12
      end
    end
  end

  # -- R8: through the engine (a ship gate) -----------------------------------------

  test "R8: a ComplexBird sure its partner sings the preferred song acts as a ConvergentBird" do
    for {w, d_max, h} <- [
          {4, 7, {:medium, :t1, :east}},
          {8, 5, {:soft, :t1, :north}},
          {8, 5, @silence}
        ] do
      opts = [width: w, height: w, d_max: d_max, preferred_token: :t1]
      complex = Meadow.complex(opts)

      certain =
        complex.dims.states
        |> Enum.zip(complex.d)
        |> Enum.map(fn {{_, _, kind}, p} -> if kind == :mine, do: p, else: 0.0 end)
        |> M.normalise()

      a = read(tick(fresh(%{complex | d: certain}), 0, h)).first
      b = read(tick(fresh(Meadow.convergent(opts)), 0, h)).first

      for action <- complex.actions, do: assert_in_delta(a[action], b[action], 1.0e-12)
    end
  end

  test "R8: ComplexBird gives :stay and singing bit-equal probability", %{results: r} do
    for pref <- @tokens, b <- @bearings, amp <- [:soft, :medium] do
      got = r[{:complex, :normal, pref, {amp, pref, b}}]
      assert got.sing == got.stay
    end
  end

  test "R8: `due` follows from singing right after the partner's preferred song, and from nothing else" do
    bundle = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])
    states = bundle.dims.states
    index = states |> Enum.with_index() |> Map.new()

    due_mass = fn action, from ->
      column = Enum.map(bundle.b[action], &Enum.at(&1, Map.fetch!(index, from)))

      states
      |> Enum.zip(column)
      |> Enum.reduce(0.0, fn {{_, _, _, _, due}, p}, acc -> if due, do: acc + p, else: acc end)
    end

    assert_in_delta due_mass.(:sing_t1, {2, 0, :mine, true, false}), 1.0, 1.0e-12
    assert due_mass.(:stay, {2, 0, :mine, true, false}) == 0.0
    assert due_mass.(:move_east, {2, 0, :mine, true, false}) == 0.0
    # Not after silence.
    assert due_mass.(:sing_t1, {2, 0, :mine, false, false}) == 0.0
    # Never for a partner that sings a different song.
    for action <- bundle.actions, sang <- [false, true] do
      assert due_mass.(action, {2, 0, :other, sang, false}) == 0.0
    end

    # The control arm without "right after the partner's song".
    any = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1, answer_needs_song: false])
    column = Enum.map(any.b.sing_t1, &Enum.at(&1, Map.fetch!(index, {2, 0, :mine, false, false})))

    mass =
      states
      |> Enum.zip(column)
      |> Enum.filter(fn {s, _} -> elem(s, 4) end)
      |> Enum.map(&elem(&1, 1))
      |> Enum.sum()

    assert_in_delta mass, 1.0, 1.0e-12
    assert any.a == bundle.a and any.c == bundle.c and any.d == bundle.d
  end

  test "R8: the raised rate is 1/2 when due, 1/6 otherwise, and a partner that sings keeps its tile" do
    bundle = Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])
    states = bundle.dims.states
    index = states |> Enum.with_index() |> Map.new()

    for {from, rate} <- [
          {{2, 0, :mine, false, true}, 0.5},
          {{2, 0, :mine, false, false}, 1 / 6},
          {{2, 0, :other, true, false}, 1 / 6}
        ] do
      column = Enum.map(bundle.b.stay, &Enum.at(&1, Map.fetch!(index, from)))
      next = Enum.zip(states, column)
      sang = for {{dx, dy, _, true, _}, p} <- next, p > 0.0, do: {{dx, dy}, p}

      assert [{{2, 0}, p}] = sang
      assert_in_delta p, rate, 1.0e-12
    end
  end

  # -- R9 -------------------------------------------------------------------------

  test "R9: SwapContext with the bird's own C round-trips on both bundles" do
    for bundle <- [
          Meadow.complex(width: 4, height: 4, preferred_token: :t1),
          Meadow.resonant(@resonant_opts ++ [preferred_token: :t1])
        ] do
      agent = fresh(bundle)
      {swapped, []} = ActiveInferenceAgent.cmd(agent, {SwapContext, %{c: bundle.c}})
      assert swapped.state.bundle == bundle
    end
  end

  # -- Report ---------------------------------------------------------------------

  defp report(results) do
    case System.get_env("MEADOW_SONG_REPORT") do
      nil -> :ok
      path -> File.write!(path, Enum.join(report_lines(results), "\n") <> "\n")
    end
  end

  defp span(values) do
    {lo, hi} = Enum.min_max(values)
    "#{Float.round(lo, 4)} to #{Float.round(hi, 4)}"
  end

  defp report_lines(r) do
    get = fn tier, variant, pref, h -> Map.fetch!(r, {tier, variant, pref, h}) end

    own = fn tier, variant, amps, f ->
      for pref <- @tokens,
          amp <- amps,
          b <- @bearings,
          do: f.(get.(tier, variant, pref, {amp, pref, b}), b)
    end

    other = fn tier, amps, f ->
      for pref <- @tokens,
          amp <- amps,
          o <- others(pref),
          b <- @bearings,
          do: f.(get.(tier, :normal, pref, {amp, o, b}), b)
    end

    pairs = fn tier, amps, f ->
      for pref <- @tokens, amp <- amps, b <- @bearings, o <- others(pref) do
        f.(get.(tier, :normal, pref, {amp, pref, b}), b) -
          f.(get.(tier, :normal, pref, {amp, o, b}), b)
      end
    end

    r1 = fn tier, variant ->
      for b <- @bearings,
          do:
            tv(
              get.(tier, variant, :t1, {:medium, :t1, b}),
              get.(tier, variant, :t4, {:medium, :t1, b})
            )
    end

    gap = fn x, _b -> x.sing - x.stay end
    mine = fn x, _b -> x.marginals.mine end
    lean = fn x, b -> toward(x, b) - away(x, b) end
    hold = fn x, _b -> x.stay + x.sing end
    silence = for pref <- @tokens, do: get.(:resonant, :normal, pref, @silence)

    [
      "Single decisions on scripted observations (no partner). Lowest to highest over every preferred song,",
      "direction and, where it applies, other song.",
      "",
      "R0  Resonant |P(mine) - 0.25|, song it prefers (soft, medium): #{span(Enum.map(own.(:resonant, :normal, [:soft, :medium], mine), &abs(&1 - 0.25)))}",
      "R0  Resonant |P(mine) - 0.25|, a different song (soft, medium): #{span(Enum.map(other.(:resonant, [:soft, :medium], mine), &abs(&1 - 0.25)))}",
      "R1  Complex TV(t1 bird, t4 bird) after medium t1: #{span(r1.(:complex, :normal))}; flat C: #{span(r1.(:complex, :flat))}",
      "R1  Resonant TV: #{span(r1.(:resonant, :normal))}; flat C: #{span(r1.(:resonant, :flat))}",
      "R2  Complex toward - away after the song it prefers (soft, medium): #{span(own.(:complex, :normal, [:soft, :medium], lean))}",
      "R2  Complex toward - away after a different song (soft, medium): #{span(other.(:complex, [:soft, :medium], lean))}",
      "R2  Complex P(toward) own - Other (soft, medium): #{span(pairs.(:complex, [:soft, :medium], &toward/2))}",
      "R2  Resonant P(toward | moves), medium: own #{span(own.(:resonant, :normal, [:medium], &toward_given_move/2))}; Other #{span(other.(:resonant, [:medium], &toward_given_move/2))}; flat C #{span(own.(:resonant, :flat, [:medium], &toward_given_move/2))}",
      "R2  Resonant P(toward | moves) own - Other, medium: #{span(pairs.(:resonant, [:medium], &toward_given_move/2))}",
      "R3  Complex P(mine) after own medium: #{span(own.(:complex, :normal, [:medium], mine))}; after Other medium: #{span(other.(:complex, [:medium], mine))}",
      "R3  Complex P(mine) after own soft: #{span(own.(:complex, :normal, [:soft], mine))}; own loud: #{span(own.(:complex, :normal, [:loud], mine))} (reported, not gated)",
      "R3  Resonant P(mine) after own medium: #{span(own.(:resonant, :normal, [:medium], mine))}; after Other medium: #{span(other.(:resonant, [:medium], mine))}",
      "R3  Resonant P(mine) after own soft: #{span(own.(:resonant, :normal, [:soft], mine))}; own loud: #{span(own.(:resonant, :normal, [:loud], mine))} (reported, not gated)",
      "R4  Resonant P(sing) - P(stay) after own medium: #{span(own.(:resonant, :normal, [:medium], gap))}; flat C: #{span(own.(:resonant, :flat, [:medium], gap))}",
      "R4  Resonant P(sing) - P(stay) after own soft: #{span(own.(:resonant, :normal, [:soft], gap))}; flat C: #{span(own.(:resonant, :flat, [:soft], gap))}",
      "R4  Resonant P(sing) - P(stay) after own loud: #{span(own.(:resonant, :normal, [:loud], gap))} (reported, not gated)",
      "R4  Resonant |P(sing) - P(stay)| after Other (soft, medium): #{span(Enum.map(other.(:resonant, [:soft, :medium], gap), &abs/1))}; after silence: #{span(Enum.map(silence, &abs(&1.sing - &1.stay)))}",
      "R5  no raised rate, |P(sing) - P(stay)|: #{span(for pref <- @tokens, h <- r4_histories(pref), do: abs(gap.(get.(:resonant, :no_raise, pref, h), nil)))}",
      "R5b one-step plans, |P(sing) - P(stay)|: #{span(for pref <- @tokens, h <- r4_histories(pref), do: abs(gap.(get.(:resonant, :one_step, pref, h), nil)))}",
      "",
      "Reported for the page text:",
      "Complex after the song it prefers (soft, medium): P(toward) #{span(own.(:complex, :normal, [:soft, :medium], &toward/2))}; P(hold) #{span(own.(:complex, :normal, [:soft, :medium], hold))}",
      "Resonant after the song it prefers, medium: P(sing) #{span(own.(:resonant, :normal, [:medium], fn x, _ -> x.sing end))}; P(stay) #{span(own.(:resonant, :normal, [:medium], fn x, _ -> x.stay end))}; P(toward) #{span(own.(:resonant, :normal, [:medium], &toward/2))}",
      "Resonant after a different song, medium: P(toward) #{span(other.(:resonant, [:medium], &toward/2))}"
    ]
  end
end
