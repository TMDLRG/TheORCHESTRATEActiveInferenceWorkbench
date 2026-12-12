defmodule WorkbenchWeb.Regressions.Issue275RestartUnknownWorldTest do
  @moduledoc """
  #275 -- Studio Restart silently compiled the agent for `tiny_open_goal` when the
  world it was built for no longer exists, changing geometry while the row still
  recorded the removed world. It now refuses with an `unknown_world` error.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: [275]
  @moduletag :capture_log

  alias AgentPlane.{Instances, Runtime}
  alias WorkbenchWeb.RunOwners

  @endpoint WorkbenchWeb.Endpoint
  @owner "owner-275-0123456789abcdef"

  test "restart of an agent whose recorded world is gone is refused and changes nothing" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    :ok = WorldModels.Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    {:ok, _} =
      Instances.create(
        agent_id: "agent-275",
        spec_id: "example-l1-hello-pomdp",
        state: :stopped,
        pid: nil,
        world_id: :world_removed_275
      )

    :ok = RunOwners.claim_agent("agent-275", @owner)

    conn = Plug.Test.init_test_session(build_conn(), %{"owner_id" => @owner})
    {:ok, view, _} = live(conn, "/studio/agents/agent-275")
    html = render_hook(view, "restart", %{})

    assert html =~ "world_removed_275"
    assert html =~ "no longer exists" or html =~ "unknown world"
    assert Runtime.whereis("agent-275") == nil
    assert {:ok, %{state: :stopped, world_id: :world_removed_275}} = Instances.get("agent-275")
  end
end
