defmodule WorkbenchWeb.Regressions.Issue185WorldSpecDedupeTest do
  @moduledoc """
  #185 — every `/world` Start registered a fresh random-id spec, so the specs table
  only ever grew. Identical parameters now map to one content-addressed spec id.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [185]
  @moduletag :capture_log

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WorkbenchWeb.Endpoint

  alias WorldModels.AgentRegistry

  test "starting the same configuration twice registers one spec" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    before = length(AgentRegistry.list_specs())

    for _ <- 1..3 do
      {:ok, view, _} = live(build_conn(), "/world")
      render_click(view, "create_episode", %{})
    end

    created = length(AgentRegistry.list_specs()) - before
    assert created == 1, "expected 1 new spec for 3 identical starts, got #{created}"
  end
end
