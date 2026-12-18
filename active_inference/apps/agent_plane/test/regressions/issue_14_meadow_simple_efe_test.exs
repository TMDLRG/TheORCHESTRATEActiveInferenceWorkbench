defmodule AgentPlane.Regressions.Issue14MeadowSimpleEfeTest do
  use ExUnit.Case, async: true
  @moduletag issue: [14]
  @moduletag timeout: 120_000

  alias AgentPlane.{ActiveInferenceAgent, MeadowObsAdapter}
  alias AgentPlane.Actions.{Perceive, Plan}
  alias AgentPlane.BundleBuilder.Meadow
  alias SharedContracts.Blanket
  alias WorldPlane.Worlds.BirdMeadow.HearingModel

  @w 4
  @h 4

  defp simple(token),
    do:
      Meadow.simple(
        width: @w,
        height: @h,
        preferred_token: token,
        action_selection: :argmax,
        policy_depth: 1
      )

  defp col(a, o, s), do: a |> Enum.at(o) |> Enum.at(s)

  defp supported?(amp, tok, brg) do
    if amp == :silence, do: tok == :none and brg == :none, else: tok != :none and brg != :none
  end

  test "A puts (almost) no mass on observations the blanket forbids (silence with a token, ...)" do
    b = simple(:t1)

    for s <- 0..(@w * @h - 1) do
      bad =
        for o <- 0..(MeadowObsAdapter.n_obs() - 1),
            {_ws, amp, tok, brg, _self} = MeadowObsAdapter.decode_index(o),
            not supported?(amp, tok, brg),
            reduce: 0.0,
            do: (acc -> acc + col(b.a, o, s))

      assert bad < 1.0e-3, "state #{s}: #{bad} on impossible combinations"
    end
  end

  test "hearing is state dependent and matches the world's HearingModel for the nominal landscape" do
    b = simple(:t1)
    posts = Meadow.song_posts(@w, @h)

    expected = fn {c, r} = pos ->
      heard =
        for {tok, post} <- posts,
            amp = HearingModel.attenuate(HearingModel.distance(post, pos)),
            amp > 0.0 and HearingModel.distance(post, pos) > 0,
            do: {amp, HearingModel.distance(post, pos), tok, post}

      case Enum.sort_by(heard, fn {amp, d, tok, _} -> {-amp, d, tok} end) do
        [] ->
          {:silence, :none, :none}

        [{amp, _, tok, post} | _] ->
          {HearingModel.bin_amp(amp), tok, HearingModel.bearing_of(post, {c, r})}
      end
    end

    tops =
      for s <- 0..(@w * @h - 1) do
        # marginal over wall_sig / self_sang of the hearing triple, most likely triple
        by_triple =
          for o <- 0..(MeadowObsAdapter.n_obs() - 1), reduce: %{} do
            acc ->
              {_ws, amp, tok, brg, _self} = MeadowObsAdapter.decode_index(o)
              Map.update(acc, {amp, tok, brg}, col(b.a, o, s), &(&1 + col(b.a, o, s)))
          end

        {triple, _p} = Enum.max_by(by_triple, fn {_t, p} -> p end)
        assert triple == expected.({rem(s, @w), div(s, @w)})
        triple
      end

    assert length(Enum.uniq(tops)) > 3
  end

  # A real-looking observation: the bird stands at (0, 0) and hears a medium t1
  # song to the south (exactly what the nominal landscape predicts there).
  defp efe_after_obs(bundle) do
    obs =
      SharedContracts.ObservationPacket.new(%{
        t: 0,
        channels: %{
          wall_sig: :near_wall,
          hearing_amp: :medium,
          hearing_token: :t1,
          hearing_bearing: :south,
          self_sang_token: :none
        },
        world_run_id: "i14",
        terminal?: false,
        blanket: Blanket.meadow_default()
      })

    agent = ActiveInferenceAgent.fresh("me", bundle, Blanket.meadow_default())
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
    {a2.state.last_g, a2.state.policy_posterior}
  end

  test "expected free energy now differs across policies (was constant to 1e-15)" do
    {g, _} = efe_after_obs(simple(:t1))
    assert Enum.max(g) - Enum.min(g) > 1.0e-2
  end

  test "preferred_token steers the policy posterior" do
    {_, p1} = efe_after_obs(simple(:t1))
    {_, p4} = efe_after_obs(simple(:t4))
    tv = 0.5 * (Enum.zip(p1, p4) |> Enum.map(fn {a, b} -> abs(a - b) end) |> Enum.sum())
    assert tv > 0.02, "total variation between t1 and t4 policy posteriors: #{tv}"
  end
end

defmodule AgentPlane.Regressions.Issue14MeadowConformanceTest do
  @moduledoc "World-vs-model conformance: nothing the real BirdMeadow emits is impossible under A."
  use ExUnit.Case, async: true
  @moduletag issue: [14]
  @moduletag timeout: 120_000

  alias AgentPlane.{BundleBuilder.Meadow, MeadowObsAdapter}
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.Worlds.BirdMeadow

  test "every observation the world emits has support in the true state's A column (simple + complex)" do
    :rand.seed(:exsss, {14, 14, 14})
    w = 4
    h = 4
    simple = Meadow.simple(width: w, height: h, preferred_token: :t1, policy_depth: 1)
    complex = Meadow.complex_position(width: w, height: h, preferred_token: :t1, policy_depth: 1)
    n_token = length(MeadowObsAdapter.token_values())
    actions = Blanket.meadow_default().action_vocabulary
    {:ok, world} = BirdMeadow.start_link(width: w, height: h)
    :ok = BirdMeadow.add_bird(world, "a", {0, 0})
    :ok = BirdMeadow.add_bird(world, "b", {3, 3})

    for _ <- 1..60 do
      m =
        for id <- ["a", "b"], into: %{} do
          {id, %ActionPacket{t: 0, action: Enum.random(actions), agent_id: id}}
        end

      {:ok, obs_map} = BirdMeadow.multi_step(world, m)
      pos = BirdMeadow.peek(world).positions

      for {id, obs} <- obs_map do
        o = obs |> MeadowObsAdapter.to_obs_vector() |> Enum.find_index(&(&1 == 1.0))
        {c, r} = Map.fetch!(pos, id)
        s = r * w + c

        simple_col = Enum.map(simple.a, &Enum.at(&1, s))
        assert Enum.at(simple_col, o) >= 1.0e-4 * Enum.max(simple_col), "simple #{id} obs #{o}"

        cs = for pt <- 0..(n_token - 1), pp <- 0..1, do: s * n_token * 2 + pt * 2 + pp
        best = cs |> Enum.map(fn st -> complex.a |> Enum.at(o) |> Enum.at(st) end) |> Enum.max()
        assert best >= 1.0e-4, "complex #{id} obs #{o}: no partner state explains it"
      end
    end
  end
end
