defmodule AgentPlane.Regressions.Issue14MeadowTiersTest do
  @moduledoc """
  #14 model arm (`docs/decisions/audit-14-meadow-tiers.md`). Simple, Complex and Resonant
  birds planned over the world's nine actions, four of them songs their model cannot tell
  apart, so a bird sang every song alike. They now have ConvergentBird's six actions, with
  one song of their own (`Meadow.bird_actions/1`).

  Preference gates use the 5-class projection of the policy posterior {stationary = stay +
  singing, N, E, S, W} by first action, never action labels: a t1 bird's `sing_t1` and a t4
  bird's `sing_t4` never match. The tick-0 identity gate (T14-pin) is in
  `meadow_other_tiers_unchanged_test.exs`.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{Act, Perceive, Plan}
  alias AgentPlane.BundleBuilder.{Meadow, MeadowOffset}
  alias SharedContracts.{ActionPacket, Blanket, ObservationPacket}
  alias WorldPlane.Worlds.BirdMeadow

  @moduletag issue: [14]
  @moduletag timeout: 300_000

  @blanket Blanket.meadow_default()
  @tokens [:t1, :t2, :t3, :t4]
  @moves [:move_north, :move_south, :move_east, :move_west]

  # The reference observations of the decision doc: {wall_sig, amp, token, bearing}.
  @observations [
    silence: {:near_wall, :silence, :none, :none},
    medium_t1_south: {:near_wall, :medium, :t1, :south},
    loud_t4_east: {:open, :loud, :t4, :east}
  ]

  # HEAD (f66d07e) digests of `Meadow.convergent/1` without its bundle_id, measured by
  # this file on master's code (`audit-rest-evidence/14/before_tests.log`).
  @head_convergent_digest "0A681083ECE54B61AF9768FA996E3634A53CFCF60928E63FEE198E385C09E6CF"

  defp tier(:simple, t), do: Meadow.simple(width: 4, height: 4, preferred_token: t)

  defp tier(:complex, t),
    do: Meadow.complex_position(width: 4, height: 4, preferred_token: t, policy_depth: 1)

  defp tier(:resonant, t),
    do: Meadow.resonant_swap(width: 4, height: 4, preferred_token: t, policy_depth: 1)

  defp packet({ws, amp, tok, brg}) do
    ObservationPacket.new(%{
      t: 0,
      channels: %{
        wall_sig: ws,
        hearing_amp: amp,
        hearing_token: tok,
        hearing_bearing: brg,
        self_sang_token: :none
      },
      world_run_id: "i14",
      terminal?: false,
      blanket: @blanket
    })
  end

  defp plan(bundle, obs) do
    agent = ActiveInferenceAgent.fresh("i14", bundle, @blanket)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: packet(obs)}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
    a2.state
  end

  defp project(policies, posterior) do
    zero = Map.new([:stationary | @moves], &{&1, 0.0})

    policies
    |> Enum.zip(posterior)
    |> Enum.reduce(zero, fn {[first | _], q}, acc ->
      Map.update!(acc, if(first in @moves, do: first, else: :stationary), &(&1 + q))
    end)
  end

  defp projected(bundle, obs), do: project(bundle.policies, plan(bundle, obs).policy_posterior)

  defp tv(p, q), do: 0.5 * Enum.sum(for {k, v} <- p, do: abs(v - Map.fetch!(q, k)))

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  test "T14a (construction check): a bird has six actions, and its one song is its own" do
    for t <- @tokens do
      own = [:stay | @moves] ++ [:"sing_#{t}"]
      assert Meadow.bird_actions(t) == own
      assert Meadow.bird_actions(t) == MeadowOffset.actions(t)

      for name <- [:simple, :complex, :resonant] do
        bundle = tier(name, t)
        assert bundle.actions == own, "#{name} #{t}"
        assert bundle.b |> Map.keys() |> Enum.sort() == Enum.sort(own)
        assert length(bundle.policies) == 6
      end
    end

    # The world's vocabulary keeps all four songs; so does the direction-only ConvergentBird.
    assert length(Meadow.meadow_actions()) == 9

    assert Meadow.convergent_bearing(width: 4, height: 4, preferred_token: :t1).actions ==
             Meadow.meadow_actions()
  end

  test "T14a (construction check): over 50 meadow ticks every song a Simple bird sings is its own" do
    {:ok, world} = BirdMeadow.start_link(width: 4, height: 4)
    birds = [{"a", :t3, {0, 0}, 3}, {"b", :t2, {3, 3}, 10_003}]

    agents =
      for {id, t, pos, seed} <- birds, into: %{} do
        :ok = BirdMeadow.add_bird(world, id, pos)
        bundle = Meadow.simple(width: 4, height: 4, preferred_token: t, rng_seed: seed)
        {id, {t, ActiveInferenceAgent.fresh(id, bundle, @blanket)}}
      end

    {_, sung} =
      Enum.reduce(0..49, {agents, []}, fn tick, {agents, sung} ->
        {agents, actions, sung} =
          Enum.reduce(agents, {%{}, %{}, sung}, fn {id, {t, agent}}, {next, actions, sung} ->
            {:ok, obs} = BirdMeadow.observe(world, id)
            {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
            {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
            {a3, _} = ActiveInferenceAgent.cmd(a2, Act)
            action = a3.state.last_action
            packet = ActionPacket.new(%{t: tick, action: action, agent_id: id, blanket: @blanket})
            sang = if action in [:stay | @moves], do: sung, else: [{t, action} | sung]
            {Map.put(next, id, {t, a3}), Map.put(actions, id, packet), sang}
          end)

        {:ok, _} = BirdMeadow.multi_step(world, actions)
        {agents, sung}
      end)

    GenServer.stop(world)
    assert sung != []
    assert Enum.reject(sung, fn {t, action} -> action == :"sing_#{t}" end) == []
  end

  test "T14-tie: singing is a tie with staying (equal G and equal probability, bit for bit)" do
    for name <- [:simple, :complex, :resonant], t <- [:t1, :t4], {label, obs} <- @observations do
      bundle = tier(name, t)
      state = plan(bundle, obs)
      stay = Enum.find_index(bundle.policies, &(&1 == [:stay]))
      sing = Enum.find_index(bundle.policies, &(&1 == [:"sing_#{t}"]))
      assert Enum.at(state.last_g, stay) == Enum.at(state.last_g, sing), "#{name} #{t} #{label}"

      assert Enum.at(state.policy_posterior, stay) == Enum.at(state.policy_posterior, sing),
             "#{name} #{t} #{label}"
    end
  end

  test "T14b: a Simple bird's preferred song changes its action probabilities (projected TV > 0.01)" do
    for {label, obs} <- @observations do
      d = tv(projected(tier(:simple, :t1), obs), projected(tier(:simple, :t4), obs))
      assert d > 0.01, "#{label}: projected TV(t1, t4) = #{d}"
    end
  end

  # Proof (decision doc, section 2): hearing depends only on partner_token and
  # partner_present, whose transitions no action changes; C is over hearing only, so it
  # adds the same constant to every policy's expected free energy.
  test "T14d: the earlier Complex and Resonant models (complex_position/1, resonant_swap/1) ignore the preferred song and the context (projected TV < 1e-12)" do
    for name <- [:complex, :resonant], {label, obs} <- @observations do
      d = tv(projected(tier(name, :t1), obs), projected(tier(name, :t4), obs))
      assert d < 1.0e-12, "#{name} #{label}: projected TV(t1, t4) = #{d}"
    end

    for t <- [:t1, :t4], {label, obs} <- @observations do
      bundle = tier(:resonant, t)
      duet = %{bundle | c: bundle.resonant_meta.contexts.duet}
      d = tv(projected(bundle, obs), projected(duet, obs))
      assert d < 1.0e-12, "resonant #{t} #{label}: projected TV(explore, duet) = #{d}"
    end
  end

  test "ConvergentBird is HEAD's, byte for byte (only its bundle_id is minted anew)" do
    bundles =
      for size <- [4, 8], t <- @tokens do
        Meadow.convergent(width: size, height: size, preferred_token: t)
        |> Map.delete(:bundle_id)
      end

    IO.puts("#14 convergent digest: #{digest(bundles)}")
    assert digest(bundles) == @head_convergent_digest
  end
end
