defmodule AgentPlane.Regressions.Issue29LifecycleLeftoversTest do
  @moduledoc """
  #29 item 14 -- lifecycle leftovers: `stop_tracked/1` un-trashed/un-archived a
  soft-deleted row; `start_tracked_agent/2` hard-matched `Instances.create/1` and
  orphaned the agent process on failure (now stops it and returns the error);
  `empty_trash/1` hid a failed transaction (now `{:error, reason}`).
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

  test "stop_tracked/1 leaves a trashed or archived row in its state" do
    {:ok, _, _} = Runtime.start_tracked_agent(spec("trash-29"))
    {:ok, %{state: :trashed}} = Runtime.trash("trash-29")

    assert {:ok, %{state: :trashed}} = Runtime.stop_tracked("trash-29")
    assert {:ok, %{state: :trashed}} = Instances.get("trash-29")

    {:ok, _, _} = Runtime.start_tracked_agent(spec("arch-29"))
    {:ok, %{state: :archived}} = Runtime.archive("arch-29")
    assert {:ok, %{state: :archived}} = Runtime.stop_tracked("arch-29")
  end

  test "empty_trash/1 reports a never-existing ids as {:ok, []} and deletes trashed ones" do
    {:ok, _, _} = Runtime.start_tracked_agent(spec("et-29"))
    {:ok, _} = Runtime.trash("et-29")
    assert {:ok, ["et-29"]} = Instances.empty_trash(["et-29"])
    assert {:ok, []} = Instances.empty_trash(["never-existed"])
  end
end
