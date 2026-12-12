defmodule WorldPlane.Regressions.Issue16And68EngineRegistryTest do
  use ExUnit.Case, async: true
  @moduletag issue: [16, 68]

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Engine, WorldRegistry, Worlds}

  defp forged(action),
    do: %ActionPacket{t: 0, action: action, agent_id: "x"}

  defp boot_world do
    id = hd(WorldRegistry.all())
    {:ok, pid} = WorldRegistry.boot(id)
    {id, pid}
  end

  test "engine rejects actions outside the blanket vocabulary without touching state" do
    {_id, pid} = boot_world()
    before = Engine.peek(pid)
    assert {:error, {:invalid_action, :teleport}} = Engine.apply_action(pid, forged(:teleport))
    assert Engine.peek(pid) == before
    WorldRegistry.stop(pid)
  end

  test "terminal is absorbing" do
    maze = Enum.find(Worlds.all(), fn m -> m.width * m.height > 1 end)

    {:ok, pid} =
      Engine.start_link(
        maze: %{maze | start: maze.goal},
        run_id: "i16-term-#{System.unique_integer([:positive])}"
      )

    assert Engine.peek(pid).terminal?
    before = Engine.peek(pid)
    r = Engine.apply_action(pid, forged(:move_west))
    assert match?({:error, :terminal}, r)
    assert Engine.peek(pid) == before
  end

  test "boot rejects unsupported channels" do
    bad = Blanket.with_observation_channels(Blanket.maze_default(), [:heard_motif])

    assert {:error, {:unsupported_channels, [:heard_motif]}} =
             WorldRegistry.boot(hd(WorldRegistry.all()), blanket: bad)
  end

  test "boot rejects non-binary run_id" do
    assert {:error, {:invalid_run_id, :atom_key}} =
             WorldRegistry.boot(hd(WorldRegistry.all()), run_id: :atom_key)
  end

  test "lifecycle calls on a stopped world do not exit" do
    {_id, pid} = boot_world()
    assert :ok = WorldRegistry.stop(pid)
    assert WorldRegistry.terminal?(pid) == false
    assert {:error, :not_running} = WorldRegistry.reset(pid)
    assert :ok = WorldRegistry.stop(pid)
    assert {:error, :not_running} = WorldRegistry.step(pid, forged(:move_north))
  end

  test "Engine.stop on an unknown id does not raise" do
    assert :ok = Engine.stop("no-such-run")
  end
end
