Code.require_file("../support/two_level_helper.exs", __DIR__)

defmodule AgentPlane.TwoLevel.RunGatesTest do
  @moduledoc """
  The multi-step construction gates of `docs/decisions/l5-two-level-model.md`, section 3:
  T-f, the update schedule, T-sum over a run, T-episode, and the one-region case.

  They run on `corridor_turns` (and `tiny_open_goal` for one region) and replay a scripted
  action list; none prints or asserts arrival at the goal (section 3, "No preview of the
  experiment").
  """
  use ExUnit.Case, async: true

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{Act, BeginEpisode, HierarchicalPlan, Perceive, Step}
  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.TwoLevelFixture, as: Fixture
  alias SharedContracts.ActionPacket
  alias WorldPlane.{Engine, Worlds}

  @moduletag timeout: 600_000

  # Moves that stay inside the corridor and never end on the goal: blocked moves north
  # hold the agent in its first region, then it walks east into the next and back.
  @script [
    :move_north,
    :move_north,
    :move_north,
    :move_north,
    :move_east,
    :move_east,
    :move_south,
    :move_north,
    :move_west,
    :move_north
  ]

  defp world(maze) do
    {:ok, pid} =
      Engine.start_link(
        maze: maze,
        blanket: Fixture.blanket(maze),
        run_id: "two-level-#{System.unique_integer([:positive])}"
      )

    pid
  end

  defp max_abs(xs, ys), do: Enum.zip_with(xs, ys, &abs(&1 - &2)) |> Enum.max()

  # Replay the script: at each tick perceive the world's observation, plan with `params`,
  # then apply the SCRIPTED action (not the planned one). Returns one record per tick.
  defp replay(maze, params, script \\ @script) do
    engine = world(maze)
    agent = maze |> Fixture.bundle() |> Fixture.agent(maze)

    {ticks, _agent} =
      Enum.map_reduce(script, agent, fn action, agent ->
        obs = Engine.current_observation(engine)
        refute obs.terminal?
        {perceived, []} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
        {planned, []} = ActiveInferenceAgent.cmd(perceived, {HierarchicalPlan, params})

        {:ok, _next} =
          Engine.apply_action(engine, %ActionPacket{t: obs.t, action: action, agent_id: "replay"})

        # The world took the scripted action, so the agent must believe it took it too.
        acted = %{planned | state: %{planned.state | last_action: action}}

        {%{
           perceived: perceived.state.marginal_state_belief,
           planned: planned.state.marginal_state_belief,
           upper: planned.state.upper,
           bundle: planned.state.bundle,
           region: obs.channels.region,
           t: planned.state.t
         }, acted}
      end)

    :ok = Engine.stop(engine)
    ticks
  end

  test "T-f: with the upper level on and off the tile beliefs are the same at every step" do
    maze = Worlds.corridor_turns()
    on = replay(maze, %{})
    off = replay(maze, %{message: :uniform})
    swapped = replay(maze, %{message: %{swap_seed: 3}})

    gaps =
      for other <- [off, swapped], {a, b} <- Enum.zip(on, other), key <- [:perceived, :planned] do
        max_abs(Map.fetch!(a, key), Map.fetch!(b, key))
      end

    IO.puts(
      "[l5 gate] T-f corridor_turns: max tile-belief difference over #{length(on)} steps = #{Enum.max(gaps)}"
    )

    assert Enum.max(gaps) <= 1.0e-12

    # Planning does not move the belief either: Plan's belief is Perceive's.
    for tick <- on, do: assert(max_abs(tick.perceived, tick.planned) <= 1.0e-12)
  end

  test "the upper level steps on the first tick, when the region changes, and at the latest 3 ticks after" do
    maze = Worlds.corridor_turns()
    ticks = replay(maze, %{})

    schedule =
      for tick <- ticks, do: {tick.t, tick.region, tick.upper.ran?, tick.upper.ticks_since}

    assert schedule == [
             # first tick
             {0, 0, true, 0},
             {1, 0, false, 1},
             {2, 0, false, 2},
             # 3 ticks after the last step
             {3, 0, true, 0},
             {4, 0, false, 1},
             {5, 0, false, 2},
             {6, 0, true, 0},
             # the region changed
             {7, 1, true, 0},
             # and changed back
             {8, 0, true, 0},
             {9, 0, false, 1}
           ]

    for tick <- ticks do
      # The message is held between steps, and the bundle never carries it.
      assert tick.upper.region == tick.region
      assert tick.upper.current_region == tick.region
      assert tick.upper.certainty >= 0.99
      assert tick.bundle == hd(ticks).bundle
    end

    held =
      for [a, b] <- Enum.chunk_every(ticks, 2, 1, :discard),
          not b.upper.ran?,
          do: a.upper.message == b.upper.message

    assert held != [] and Enum.all?(held)
  end

  test "T-sum: at every upper step of a run the upper belief is the tile belief summed by region, and F is equal across plans" do
    maze = Worlds.corridor_turns()
    two_level = Fixture.bundle(maze).two_level

    for params <- [%{}, %{message: :uniform}, %{message: %{swap_seed: 3}}],
        %{upper: %{ran?: true} = upper} = tick <- replay(maze, params) do
      by_hand =
        for s <- 0..(two_level.n_regions - 1) do
          Enum.sum(for {tile, ^s} <- two_level.region_of, do: Enum.at(tick.perceived, tile))
        end

      total = Enum.sum(by_hand)
      assert max_abs(upper.belief, Enum.map(by_hand, &(&1 / total))) <= 1.0e-12
      assert max_abs(upper.q, upper.belief) <= 1.0e-12
      assert Enum.max(upper.f) - Enum.min(upper.f) <= 1.0e-12
      assert_in_delta Enum.sum(upper.message), 1.0, 1.0e-12
    end
  end

  test "the random-region control swaps two entries of the message at an upper step, by its own seed" do
    maze = Worlds.corridor_turns()
    two_level = Fixture.bundle(maze).two_level

    for seed <- [1, 2, 3, 4],
        %{upper: %{ran?: true} = upper} <- replay(maze, %{message: %{swap_seed: seed}}) do
      near = Map.fetch!(two_level.upper.neighbours, upper.region)
      assert upper.drawn in near
      assert Enum.sort(upper.message) == Enum.sort(upper.predicted_message)

      {expected, drawn} =
        TwoLevel.swap_message(
          upper.predicted_message,
          upper.region,
          two_level.upper,
          seed,
          upper.updated_t
        )

      assert {upper.message, upper.drawn} == {expected, drawn}
    end

    # With one neighbour the message is unchanged; with none nothing is drawn.
    m = [0.2, 0.7, 0.1]
    assert TwoLevel.swap_message(m, 0, %{neighbours: %{0 => [1]}}, 9, 0) == {m, 1}
    assert TwoLevel.swap_message(m, 0, %{neighbours: %{0 => []}}, 9, 0) == {m, nil}
    # The most likely neighbour (ties to the lowest id) trades places with the drawn one.
    draws = for t <- 0..40, do: TwoLevel.swap_message(m, 1, %{neighbours: %{1 => [0, 2]}}, 9, t)
    assert {[0.2, 0.7, 0.1], 0} in draws
    assert {[0.1, 0.7, 0.2], 2} in draws
    assert Enum.uniq(draws) |> length() == 2
  end

  test "T-episode: a second episode updates m on its first tick; a new agent and a new episode have no upper state" do
    maze = Worlds.corridor_turns()
    engine = world(maze)
    agent = maze |> Fixture.bundle() |> Fixture.agent(maze)
    assert agent.state.upper == nil

    obs = Engine.current_observation(engine)
    {a1, []} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, []} = ActiveInferenceAgent.cmd(a1, HierarchicalPlan)
    {a3, [_emit]} = ActiveInferenceAgent.cmd(a2, Act)
    assert a3.state.upper.ran? and a3.state.upper.updated_t == 0

    # One more tick in the same region: held.
    {:ok, obs} =
      Engine.apply_action(engine, %ActionPacket{t: 0, action: :move_north, agent_id: "x"})

    a3 = %{a3 | state: %{a3.state | last_action: :move_north}}
    {a4, []} = ActiveInferenceAgent.cmd(a3, {Perceive, %{observation: obs}})
    {a5, []} = ActiveInferenceAgent.cmd(a4, HierarchicalPlan)
    refute a5.state.upper.ran?
    assert a5.state.t == 1

    # The world goes back to its start; the agent begins a new episode.
    first = Engine.reset(engine)
    {begun, []} = ActiveInferenceAgent.cmd(a5, BeginEpisode)
    assert begun.state.upper == nil
    assert begun.state.t == -1
    assert begun.state.bundle.c == a5.state.bundle.c

    {b1, []} = ActiveInferenceAgent.cmd(begun, {Perceive, %{observation: first}})
    {b2, []} = ActiveInferenceAgent.cmd(b1, HierarchicalPlan)
    assert b2.state.upper.ran?
    assert b2.state.upper.updated_t == 0
    assert b2.state.upper.message == a2.state.upper.message

    :ok = Engine.stop(engine)
  end

  test "Step plans a two-level bundle with HierarchicalPlan" do
    maze = Worlds.corridor_turns()
    engine = world(maze)
    agent = maze |> Fixture.bundle() |> Fixture.agent(maze)
    obs = Engine.current_observation(engine)
    :ok = Engine.stop(engine)

    {stepped, directives} = ActiveInferenceAgent.cmd(agent, {Step, %{observation: obs}})
    assert Enum.any?(directives, &match?(%Jido.Agent.Directive.Emit{}, &1))
    assert stepped.state.upper.ran?
    assert stepped.state.last_action in agent.state.bundle.actions
  end

  test "one region (tiny_open_goal): the lower level runs alone, with m = 1" do
    maze = Worlds.tiny_open_goal()
    engine = world(maze)
    bundle = Fixture.bundle(maze)
    agent = Fixture.agent(bundle, maze)
    obs = Engine.current_observation(engine)
    assert obs.channels.region == 0
    :ok = Engine.stop(engine)

    {perceived, []} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {planned, []} = ActiveInferenceAgent.cmd(perceived, HierarchicalPlan)
    {off, []} = ActiveInferenceAgent.cmd(perceived, {HierarchicalPlan, %{message: :uniform}})

    assert planned.state.upper.message == [1.0]
    assert planned.state.upper.policy_posterior == [1.0]
    assert planned.state.policy_posterior == off.state.policy_posterior
    assert planned.state.last_action in bundle.actions
  end
end
