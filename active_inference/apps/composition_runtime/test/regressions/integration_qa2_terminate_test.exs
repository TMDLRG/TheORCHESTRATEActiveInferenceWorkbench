defmodule CompositionRuntime.Regressions.IntegrationQa2TerminateTest do
  @moduledoc """
  An agent that crashes is restarted by its supervisor under a new pid, and the broker
  learns that pid a moment later. In between, `terminate/1` and a redeploy knew only the
  dead pid: the restarted agent was left running for good, and the redeploy was refused
  because its own agent "is already running".
  """
  use ExUnit.Case, async: false

  @moduletag :capture_log

  alias AgentPlane.Runtime
  alias CompositionRuntime.TestSupport, as: S

  setup do
    S.clean_slate()
    n = System.unique_integer([:positive])
    id = "qa2-comp-#{n}"
    agents = [S.agent("qa2-a-#{n}"), S.agent("qa2-b-#{n}")]
    composition = %{composition_id: id, agents: agents, wires: []}
    {:ok, ^id} = CompositionRuntime.deploy(composition)
    on_exit(fn -> for a <- agents, do: Runtime.stop_agent(a.agent_id) end)
    %{id: id, composition: composition, crashed: hd(agents).agent_id}
  end

  # Crash the agent and return as soon as its supervisor has the new process.
  defp crash(agent_id) do
    old = Runtime.whereis(agent_id)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, :process, ^old, _}, 2_000
    await(fn -> Runtime.whereis(agent_id) not in [nil, old] end)
  end

  defp await(fun, tries \\ 100_000) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("condition not reached")
      true -> await(fun, tries - 1)
    end
  end

  test "terminate right after a crash leaves no agent behind", ctx do
    for _ <- 1..3 do
      crash(ctx.crashed)
      assert :ok = CompositionRuntime.terminate(ctx.id)
      assert Runtime.whereis(ctx.crashed) == nil
      assert {:ok, _} = CompositionRuntime.deploy(ctx.composition)
    end
  end

  test "a redeploy right after a crash works", ctx do
    for _ <- 1..3 do
      crash(ctx.crashed)
      assert {:ok, _} = CompositionRuntime.deploy(ctx.composition)
      agents = CompositionRuntime.SignalBroker.agents(ctx.id)
      for {agent_id, pid} <- agents, do: assert(Runtime.whereis(agent_id) == pid)
      assert map_size(agents) == 2
    end
  end
end
