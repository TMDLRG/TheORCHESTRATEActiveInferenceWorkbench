defmodule CompositionRuntime.Regressions.Issue325CrashRecoveryTest do
  @moduledoc """
  #325 -- a crashed composition agent was restarted by Jido under a new pid but never
  re-registered with the broker, so routing to it failed forever.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [325]
  @moduletag :capture_log

  alias AgentPlane.Runtime
  alias CompositionRuntime.SignalBroker
  alias CompositionRuntime.TestSupport, as: S

  setup do
    S.clean_slate()
    on_exit(&S.clean_slate/0)
    :ok
  end

  test "a killed agent is re-registered under its new pid and routing works again" do
    assert {:ok, "c-crash"} = S.deploy("c-crash", ["cr-a", "cr-b"])
    old = Runtime.whereis("cr-b")
    Process.exit(old, :kill)

    new =
      S.await(fn ->
        with pid when is_pid(pid) and pid != old <- Runtime.whereis("cr-b"),
             %{"cr-b" => ^pid} <- SignalBroker.agents("c-crash") do
          pid
        else
          _ -> false
        end
      end)

    assert Process.alive?(new)

    assert :ok =
             CompositionRuntime.route("c-crash", S.signal("t.x", %{target_agent_id: "cr-b"}))
  end

  test "an agent stopped on purpose is not resurrected or adopted" do
    assert {:ok, "c-stop"} = S.deploy("c-stop", ["st-a"])
    :ok = Runtime.stop_agent("st-a")
    S.await(fn -> SignalBroker.agents("c-stop") == %{} end)

    # give any pending recovery attempts a chance to run, then confirm nothing came back
    receive do
    after
      300 -> :ok
    end

    assert SignalBroker.agents("c-stop") == %{}
    assert Runtime.whereis("st-a") == nil
  end
end
