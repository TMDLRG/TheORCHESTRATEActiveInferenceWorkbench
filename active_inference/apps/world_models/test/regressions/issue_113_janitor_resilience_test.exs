defmodule WorldModels.Regressions.Issue113JanitorResilienceTest do
  @moduledoc """
  Issue #113 — `EventLog.Janitor` must survive Mnesia errors (stopped table,
  aborted transaction) and keep its retention timer alive instead of crashing
  into restart-intensity.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [113]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Janitor, Setup}

  setup do
    :ok = Setup.ensure_schema!()
    :ok
  end

  test "purge_older_than/1 returns a tagged error instead of exiting when Mnesia is down" do
    :stopped = :mnesia.stop()
    assert {:error, _reason} = EventLog.purge_older_than(System.system_time(:microsecond))
  end

  test "janitor survives a Mnesia outage, keeps its timer, and resumes purging" do
    old = Event.new(type: "old", provenance: %{agent_id: "j"}, ts_usec: 1)
    :ok = EventLog.append(old)
    assert length(EventLog.query(agent_id: "j")) == 1

    :stopped = :mnesia.stop()

    {:ok, pid} =
      Janitor.start_link(
        name: :janitor_113,
        interval_ms: 5,
        retention_ms: 1,
        retry_backoff_ms: 5,
        notify: self()
      )

    ref = Process.monitor(pid)

    # two failed cycles while the table is unavailable -- the worker must stay alive
    assert_receive {:janitor_purge, {:error, _}}, 2_000
    assert_receive {:janitor_purge, {:error, _}}, 2_000
    refute_received {:DOWN, ^ref, _, _, _}
    assert Process.alive?(pid)

    :ok = :mnesia.start()
    :ok = Setup.wait_for_tables!([Setup.table()], timeout_ms: 5_000)

    assert_receive {:janitor_purge, :ok}, 2_000
    assert EventLog.query(agent_id: "j") == []
    assert Process.alive?(pid)
  end
end
