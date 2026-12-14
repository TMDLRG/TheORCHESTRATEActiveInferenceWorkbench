defmodule WorkbenchWeb.Regressions.Issue29MeadowHistoryTest do
  @moduledoc "#29 item 7 -- the Meadow episode history is a bounded window."
  use ExUnit.Case, async: false

  @moduletag issue: [29]

  alias AgentPlane.BundleBuilder.Meadow
  alias WorkbenchWeb.Episode.MeadowEpisode
  alias WorldPlane.Worlds.BirdMeadow

  test "history keeps the most recent :meadow_history_limit entries; steps still count all" do
    Application.put_env(:workbench_web, :meadow_history_limit, 6)
    on_exit(fn -> Application.delete_env(:workbench_web, :meadow_history_limit) end)

    {:ok, meadow} = BirdMeadow.start_link(width: 4, height: 4)

    birds = [
      %{
        agent_id: "a",
        position: {0, 0},
        bundle: Meadow.simple(width: 4, height: 4, preferred_token: :t1)
      },
      %{
        agent_id: "b",
        position: {3, 3},
        bundle: Meadow.simple(width: 4, height: 4, preferred_token: :t1)
      }
    ]

    {:ok, ep} = MeadowEpisode.start_link(meadow_pid: meadow, birds: birds, max_steps: 20)
    for _ <- 1..8, do: {:ok, _} = MeadowEpisode.step(ep)

    snap = MeadowEpisode.snapshot(ep)
    assert snap.steps == 8
    # Two birds, so six entries are the last three of the eight steps.
    assert Enum.map(snap.history, & &1.t) == [6, 6, 7, 7, 8, 8]
  end
end
