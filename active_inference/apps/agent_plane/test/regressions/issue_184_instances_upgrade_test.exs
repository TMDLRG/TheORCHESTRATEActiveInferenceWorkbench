defmodule AgentPlane.Regressions.Issue184InstancesUpgradeTest do
  @moduledoc "#184: Instance gained `world_id`; tables written before that must keep their rows."
  use ExUnit.Case, async: false

  alias AgentPlane.{Instance, Instances}
  alias WorldModels.EventLog.Setup

  @moduletag issue: [184]

  test "an old table is upgraded in place" do
    dir = Path.join(System.tmp_dir!(), "mnesia-i184-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    :stopped = :mnesia.stop()
    old_dir = Application.get_env(:mnesia, :dir)
    Application.put_env(:mnesia, :dir, String.to_charlist(dir))

    on_exit(fn ->
      :mnesia.stop()
      if old_dir, do: Application.put_env(:mnesia, :dir, old_dir)
      File.rm_rf!(dir)
    end)

    :ok = :mnesia.start()
    table = Setup.instances_table()

    attributes = [
      :agent_id,
      :spec_id,
      :source,
      :recipe_slug,
      :pid,
      :state,
      :name,
      :started_at_usec,
      :updated_at_usec
    ]

    {:atomic, :ok} =
      :mnesia.create_table(table, attributes: attributes, index: [:state, :spec_id])

    :ok = :mnesia.dirty_write({table, "old", "spec", :studio, nil, nil, :stopped, "Old", 1, 2})

    assert {:ok, %Instance{agent_id: "old", name: "Old", state: :stopped, world_id: nil}} =
             Instances.get("old")

    {:ok, _} = Instances.create(agent_id: "new", spec_id: "spec", world_id: :forked_paths)
    assert {:ok, %Instance{world_id: :forked_paths}} = Instances.get("new")
    assert {:ok, %Instance{state: :archived}} = Instances.transition("old", :archived)
  end
end
