defmodule AgentPlane.Regressions.Issue29InstancePidRestartTest do
  @moduledoc """
  #29 item 10 — after the supervisor restarts a killed `Jido.AgentServer`, the
  `Instances` row (and the live-agent directory) still pointed at the dead pid.
  Reads now reconcile a `:live` row against the running agent: a restarted
  agent gets its new pid recorded; a vanished one is demoted to `:stopped`.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [29]
  @moduletag :capture_log

  alias AgentPlane.{BundleBuilder, Instances, JidoInstance, Runtime}
  alias SharedContracts.Blanket

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    for {id, _} <- JidoInstance.list_agents(), do: Runtime.stop_agent(id)
    :ok
  end

  defp spec(agent_id) do
    blanket = Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    %{agent_id: agent_id, bundle: bundle, blanket: blanket, goal_idx: 8}
  end

  defp await(fun, tries \\ 400) do
    cond do
      v = fun.() ->
        v

      tries == 0 ->
        flunk("condition not reached")

      true ->
        receive do
        after
          5 -> await(fun, tries - 1)
        end
    end
  end

  test "a restarted agent's new pid is recorded in the Instances row" do
    {:ok, instance, old} = Runtime.start_tracked_agent(spec("pid-29"), name: "n")
    assert instance.pid == old

    Process.exit(old, :kill)

    new =
      await(fn ->
        case Runtime.whereis("pid-29") do
          pid when is_pid(pid) and pid != old -> pid
          _ -> false
        end
      end)

    assert {:ok, %{state: :live, pid: ^new}} = Instances.get("pid-29")
    assert [%{pid: ^new}] = Instances.list() |> Enum.filter(&(&1.agent_id == "pid-29"))
  end

  test "a row whose agent is gone is left alone by reads and demoted by boot reconciliation" do
    {:ok, _instance, pid} = Runtime.start_tracked_agent(spec("gone-29"))
    # stop outside the tracked API so the row is not updated
    _ = Runtime.stop_agent("gone-29")
    await(fn -> not Process.alive?(pid) and Runtime.whereis("gone-29") == nil end)

    assert {:ok, %{state: :live, pid: ^pid}} = Instances.get("gone-29")
    assert {:ok, ids} = Instances.reconcile_orphans()
    assert "gone-29" in ids
    assert {:ok, %{state: :stopped, pid: nil}} = Instances.get("gone-29")
  end
end
