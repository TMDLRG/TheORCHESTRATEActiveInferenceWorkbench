defmodule AgentPlane.Regressions.Issue73InstancesStorageTest do
  @moduledoc """
  Issue #73 — `Instances.ensure_table!/0` picked `ram_copies` on an unnamed
  node even when the schema is disc-backed (rows vanished on a Mnesia restart)
  and `disc_copies` on a named node even with a RAM schema (`bad_type`).
  Storage must follow the schema, and creation must wait for the table.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [73]

  alias AgentPlane.Instances
  alias WorldModels.EventLog.Setup

  setup do
    :ok = Setup.ensure_schema!()
    :ok
  end

  test "a lazily created instances table is disc-backed when the schema is, and survives a restart" do
    table = Setup.instances_table()
    {:atomic, :ok} = :mnesia.delete_table(table)

    assert :ok = Instances.ensure_table!()
    assert :mnesia.table_info(table, :storage_type) == :disc_copies

    {:ok, _} = Instances.create(agent_id: "agent-73", spec_id: "spec-73")

    :stopped = :mnesia.stop()
    :ok = :mnesia.start()
    :ok = Setup.wait_for_tables!([table], timeout_ms: 5_000)

    assert {:ok, %{agent_id: "agent-73"}} = Instances.get("agent-73")
  end
end
