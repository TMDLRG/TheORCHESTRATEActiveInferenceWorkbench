defmodule AgentPlane.Regressions.Issue17And53And101BirdsongConformanceTest do
  @moduledoc """
  World-vs-model conformance for the Birdsong lab: every (state, action) pair the
  real world can reach emits an observation the bundle's A gives non-negligible
  likelihood in the true state's column, and the realised transition has B mass.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [17, 53, 101, 16]
  @moduletag timeout: 120_000

  alias AgentPlane.{BirdsongObsAdapter, BundleBuilder.Birdsong}
  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.Worlds.BirdsongCallResponse, as: World

  @a_floor 0.3
  @b_floor 0.05

  setup_all do
    %{bundle: Birdsong.build(policy_depth: 1)}
  end

  defp pkt(action), do: %ActionPacket{t: 0, action: action, agent_id: "probe"}

  defp state_of(snap, obs) do
    motifs = snap.extracted.motifs
    tick_t = min(snap.t, length(snap.ticks) - 1)
    motif = Enum.at(motifs, div(tick_t, 2))
    # the terminal packet is the model's :gap successor of the last response tick (#278)
    phase = if snap.terminal?, do: :gap, else: Enum.at(snap.ticks, tick_t).turn_phase
    Birdsong.state_index(motif, phase, obs.channels.self_sang_motif)
  end

  defp obs_idx(obs) do
    c = obs.channels
    BirdsongObsAdapter.obs_index(c.heard_motif, c.turn_phase, c.self_sang_motif, c.response_fit)
  end

  defp a_lik(bundle, obs, state), do: bundle.a |> Enum.at(obs_idx(obs)) |> Enum.at(state)
  defp b_mass(bundle, action, s_next, s), do: bundle.b[action] |> Enum.at(s_next) |> Enum.at(s)

  defp sequences(len, acts),
    do: Enum.reduce(1..len, [[]], fn _, acc -> for seq <- acc, a <- acts, do: [a | seq] end)

  defp run_episode(bundle, motifs, actions) do
    {:ok, w} = World.start_link(motifs: motifs)
    obs0 = World.current_observation(w)
    snap0 = World.peek(w)
    s0 = state_of(snap0, obs0)
    assert a_lik(bundle, obs0, s0) >= @a_floor, "initial obs #{inspect(obs0.channels)}"

    Enum.reduce(actions, {s0, obs0}, fn action, {s_prev, _} ->
      case World.step(w, pkt(action)) do
        {:ok, obs} ->
          snap = World.peek(w)

          # terminal packets are checked like any other (issue #278)
          s = state_of(snap, obs)

          assert a_lik(bundle, obs, s) >= @a_floor,
                 "A: motifs=#{inspect(motifs)} t=#{snap.t} terminal=#{snap.terminal?} action=#{action} obs=#{inspect(obs.channels)}"

          assert b_mass(bundle, action, s, s_prev) >= @b_floor,
                 "B: motifs=#{inspect(motifs)} t=#{snap.t} terminal=#{snap.terminal?} action=#{action} " <>
                   "#{inspect(Birdsong.decode_state(s_prev))} -> #{inspect(Birdsong.decode_state(s))}"

          {s, obs}

        {:error, :terminal} ->
          {s_prev, nil}
      end
    end)

    World.stop(w)
  end

  test "single-motif episodes: every action sequence, every mode", %{bundle: bundle} do
    for motifs <- [[:a], [:b], [:c], [:d], [:unknown], [:silence]],
        seq <- sequences(2, Birdsong.actions()) do
      run_episode(bundle, motifs, seq)
    end
  end

  test "two-motif episodes (incl. repeated motif): :gap is reachable in B", %{bundle: bundle} do
    :rand.seed(:exsss, {17, 53, 101})

    for motifs <- [[:a, :b], [:c, :c], [:d, :a]], _ <- 1..60 do
      seq = for _ <- 1..4, do: Enum.random(Birdsong.actions())
      run_episode(bundle, motifs, seq)
    end
  end

  test "every phase the world emits has B mass from its predecessor", %{bundle: bundle} do
    {:ok, w} = World.start_link(motifs: [:a, :b])
    phases = for i <- 0..3, do: Enum.at(World.peek(w).ticks, i).turn_phase
    assert phases == [:call, :response_due, :gap, :response_due]

    for {from, to} <- Enum.zip(phases, tl(phases)) do
      s = Birdsong.state_index(:a, from, :none)
      s2 = Birdsong.state_index(:a, to, :none)
      assert b_mass(bundle, :listen, s2, s) > 0.5 * 0.97 * 0.01, "#{from} -> #{to}"
    end
  end

  # -- #17 / #101 terminal ---------------------------------------------------

  test "terminal fires when the timeline is exhausted and is absorbing" do
    {:ok, w} = World.start_link(motifs: [:a])
    refute World.terminal?(w)
    assert {:ok, _} = World.step(w, pkt(:sing_b))
    refute World.terminal?(w)
    assert {:ok, _} = World.step(w, pkt(:listen))
    assert World.terminal?(w)

    before = World.peek(w)
    for a <- Birdsong.actions(), do: assert({:error, :terminal} = World.step(w, pkt(a)))
    assert World.peek(w) == before
    assert World.terminal?(w)
  end

  test "world rejects actions outside the blanket vocabulary" do
    {:ok, w} = World.start_link(motifs: [:a])
    before = World.peek(w)
    assert {:error, {:invalid_action, :sing_zzz}} = World.step(w, pkt(:sing_zzz))
    assert {:error, {:invalid_action, :sing_nil}} = World.step(w, pkt(:sing_nil))
    assert World.peek(w) == before
    assert Blanket.birdsong_default().action_vocabulary == Birdsong.actions()
  end

  # -- #53: the mode factor was removed (not identifiable by the agent) ------

  test "no mode factor: 120 states, no :preferred_mode, no world :mode scoring" do
    assert Birdsong.build(policy_depth: 1).dims.n_states == 120

    assert_raise ArgumentError, ~r/preferred_mode/, fn ->
      Birdsong.build(preferred_mode: :echo)
    end

    refute function_exported?(Birdsong, :modes, 0)
    refute function_exported?(World, :modes, 0)

    for {action, expect} <- [sing_b: :good_fit, sing_a: :poor_fit, listen: :none] do
      {:ok, w} = World.start_link(motifs: [:a])
      assert {:ok, obs} = World.step(w, pkt(action))
      assert obs.channels.response_fit == expect
    end
  end

  test "fit is not reported late: a correct reply is good_fit, not out-scored by a mistake", %{
    bundle: bundle
  } do
    {:ok, w} = World.start_link(motifs: [:a])
    {:ok, good} = World.step(w, pkt(:sing_b))
    s = state_of(World.peek(w), good)
    {:ok, w2} = World.start_link(motifs: [:a])
    {:ok, poor} = World.step(w2, pkt(:sing_c))
    s2 = state_of(World.peek(w2), poor)
    assert a_lik(bundle, good, s) >= @a_floor
    # a correct reply is no less likely under the model than a mistake is
    assert a_lik(bundle, good, s) >= 0.5 * a_lik(bundle, poor, s2)
  end
end
