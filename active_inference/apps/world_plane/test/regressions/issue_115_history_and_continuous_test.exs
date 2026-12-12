defmodule WorldPlane.Regressions.Issue115HistoryAndContinuousTest do
  @moduledoc """
  #115 — `Engine` history grew without bound (O(n) append, O(n) peek copy per
  step); `ContinuousWorlds` called sin(t) "1 Hz" though its period is 2π s.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [115]

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{ContinuousWorlds, Engine, Worlds}

  test "engine history keeps only the most recent :history_limit entries" do
    Application.put_env(:world_plane, :history_limit, 5)
    on_exit(fn -> Application.delete_env(:world_plane, :history_limit) end)

    blanket = Blanket.maze_default()
    {:ok, engine} = Engine.start_link(maze: Worlds.corridor_turns(), blanket: blanket)

    # bump against a wall repeatedly: the world never becomes terminal
    for t <- 1..20 do
      Engine.apply_action(
        engine,
        ActionPacket.new(%{t: t, action: :move_north, agent_id: "a", blanket: blanket})
      )
    end

    history = Engine.peek(engine).history
    assert length(history) == 5
    assert Enum.map(history, & &1.t) == Enum.to_list(16..20)
  end

  test "the continuous fixture does not claim 1 Hz (its period is 2*pi seconds)" do
    world = ContinuousWorlds.sinusoid_tracker()
    refute world.name =~ "1 Hz"
    refute world.description =~ "1 Hz"

    # sin(t): zero crossings at 0, pi, 2*pi seconds -- period 2*pi, not 1 s.
    assert_in_delta world.signal_fn.(:math.pi()), 0.0, 1.0e-9
    assert_in_delta world.signal_fn.(1.0), :math.sin(1.0), 1.0e-12
    assert world.signal_fn.(1.0) != world.signal_fn.(0.0)
  end
end
