defmodule AgentPlane.Regressions.Issue300InstancesNoLostUpdateTest do
  @moduledoc """
  Every `Instances` writer (`transition`, `rename`, `set_pid`, `repoint`) is a single
  read-modify-write transaction, so concurrent writers never undo each other.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [273, 300]

  alias AgentPlane.Instances

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    :ok
  end

  test "concurrent rename / set_pid / transition / repoint leave every field's last write intact" do
    for i <- 1..20 do
      id = "lost-#{i}"
      {:ok, row} = Instances.create(agent_id: id, spec_id: "", pid: self(), name: "old")
      other = spawn(fn -> receive do: (:stop -> :ok) end)
      parent = self()

      tasks =
        for {tag, fun} <- [
              rename: fn -> Instances.rename(id, "new") end,
              set_pid: fn -> Instances.set_pid(id, other) end,
              archive: fn -> Instances.transition(id, :archived, pid: other) end,
              repoint: fn -> Instances.repoint(row, other) end
            ] do
          Task.async(fn ->
            send(parent, {:ready, tag})
            receive do: (:go -> fun.())
          end)
        end

      for _ <- tasks, do: assert_receive({:ready, _})
      for t <- tasks, do: send(t.pid, :go)
      Task.await_many(tasks, 10_000)

      assert {:ok, final} = Instances.get(id)
      # the archive and the rename each happened exactly once and neither was undone
      assert final.state == :archived, "iteration #{i}: archive undone"
      assert final.name == "new", "iteration #{i}: rename undone"
      send(other, :stop)
    end
  end
end
