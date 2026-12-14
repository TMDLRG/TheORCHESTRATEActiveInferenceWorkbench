defmodule CompositionRuntime.Regressions.Issue324OwnershipTest do
  @moduledoc """
  #324 -- composition lifecycle acted on globally shared agent ids: terminate could
  kill an agent the composition does not own, an identical redeploy answered ok with
  an empty broker, a changed spec under the same id stayed stale, and an empty
  agent id leaked a generated agent.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [324]
  @moduletag :capture_log

  alias AgentPlane.{JidoInstance, Runtime}
  alias CompositionRuntime.SignalBroker
  alias CompositionRuntime.TestSupport, as: S

  setup do
    S.clean_slate()
    on_exit(&S.clean_slate/0)
    :ok
  end

  test "an empty agent id is rejected and starts nothing" do
    before = length(JidoInstance.list_agents())

    assert {:error, %Jido.Error.ValidationError{details: %{reason: :malformed_agent}}} =
             CompositionRuntime.deploy(%{
               composition_id: "c-empty",
               agents: [S.agent("")],
               wires: []
             })

    assert length(JidoInstance.list_agents()) == before
    assert CompositionRuntime.fetch("c-empty") == :error
  end

  test "an id declared by a deployed composition is reserved even after its agent stopped" do
    assert {:ok, "c1"} = S.deploy("c1", ["shared"])
    :ok = Runtime.stop_agent("shared")
    S.await(fn -> Runtime.whereis("shared") == nil end)

    assert {:error, %Jido.Error.ValidationError{details: %{reason: :agent_id_in_use}}} =
             S.deploy("c2", ["shared"])
  end

  test "terminate leaves an unrelated agent that reused one of its ids alone" do
    assert {:ok, "c1"} = S.deploy("c1", ["reused"])
    :ok = Runtime.stop_agent("reused")
    S.await(fn -> Runtime.whereis("reused") == nil end)
    {:ok, "reused", foreign} = Runtime.start_agent(S.agent("reused"))

    assert :ok = CompositionRuntime.terminate("c1")

    assert Runtime.whereis("reused") == foreign
    assert Process.alive?(foreign)
    Runtime.stop_agent("reused")
  end

  test "redeploying an identical composition whose agents are gone rebuilds it" do
    assert {:ok, "c-re"} = S.deploy("c-re", ["re-a"])
    :ok = Runtime.stop_agent("re-a")
    S.await(fn -> Runtime.whereis("re-a") == nil end)
    S.await(fn -> SignalBroker.agents("c-re") == %{} end)

    assert {:ok, "c-re"} = S.deploy("c-re", ["re-a"])

    pid = Runtime.whereis("re-a")
    assert is_pid(pid)
    assert %{"re-a" => ^pid} = SignalBroker.agents("c-re")
  end

  test "a changed spec under the same ids is rejected, not silently kept" do
    assert {:ok, "c-chg"} = S.deploy("c-chg", ["chg-a"])
    changed = Map.put(S.agent("chg-a"), :goal_idx, 2)

    assert {:error, %Jido.Error.ValidationError{details: %{reason: :already_deployed}}} =
             CompositionRuntime.deploy(%{composition_id: "c-chg", agents: [changed], wires: []})
  end
end
