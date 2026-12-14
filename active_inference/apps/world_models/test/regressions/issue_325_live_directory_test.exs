defmodule WorldModels.Regressions.Issue325LiveDirectoryTest do
  @moduledoc """
  #325 -- the live-agent directory trusted any locally alive pid, and a row with a
  dead pid blocked `delete_spec` until the next boot.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [325]

  alias WorldModels.{AgentRegistry, Spec}

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()

    {:ok, _} =
      AgentRegistry.register_spec(
        Spec.new(%{
          id: "spec-325",
          archetype_id: "pomdp_maze",
          family_id: "POMDP",
          primary_equation_ids: [],
          bundle_params: %{},
          blanket: %{}
        })
      )

    :ok
  end

  test "reconcile_live/1 drops a row whose pid is not the agent's server" do
    :ok = AgentRegistry.attach_live("ghost", "spec-325", self())

    assert ["ghost"] = AgentRegistry.reconcile_live(fn "ghost" -> nil end)
    assert AgentRegistry.live_for_spec("spec-325") == []
  end

  test "reconcile_live/1 keeps a row whose pid is the registered server" do
    :ok = AgentRegistry.attach_live("ok", "spec-325", self())
    me = self()

    assert [] = AgentRegistry.reconcile_live(fn "ok" -> me end)
    assert AgentRegistry.live_for_spec("spec-325") == ["ok"]
  end

  test "a row with a dead pid does not block delete_spec" do
    dead = spawn(fn -> :ok end)
    ref = Process.monitor(dead)
    assert_receive {:DOWN, ^ref, :process, ^dead, _}
    :ok = AgentRegistry.attach_live("dead", "spec-325", dead)

    assert :ok = AgentRegistry.delete_spec("spec-325")
    assert AgentRegistry.live_for_spec("spec-325") == []
  end
end
