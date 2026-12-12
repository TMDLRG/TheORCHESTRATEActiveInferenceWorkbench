defmodule WorldModels.Regressions.Issue84EventOrderTest do
  @moduledoc """
  #84 — events with the same `ts_usec` were ordered by their random id, so
  chronology could invert (`snapshot_at` reporting an earlier action as chosen).
  Ids now carry a per-node monotonic sequence between the timestamp and the
  random suffix, so same-microsecond events sort in creation order.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [84]

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  test "same-microsecond events come back in creation order (asc and desc) and snapshot_at folds the last" do
    :ok = Setup.ensure_schema!()
    start_supervised!(Writer)

    events =
      for i <- 1..200 do
        Event.new(
          type: "agent.action_emitted",
          ts_usec: 5_000,
          provenance: %{agent_id: "a-84"},
          data: %{action: i, t: i}
        )
      end

    Enum.each(events, &EventLog.append/1)
    :ok = Writer.flush()

    assert Enum.map(EventLog.query(agent_id: "a-84", order: :asc), & &1.data.t) ==
             Enum.to_list(1..200)

    assert Enum.map(EventLog.query(agent_id: "a-84", order: :desc, limit: 3), & &1.data.t) == [
             200,
             199,
             198
           ]

    assert Enum.map(EventLog.query(order: :asc, limit: 5), & &1.data.t) == [1, 2, 3, 4, 5]

    assert %{state: %{action: 200}} = EventLog.snapshot_at("a-84", 5_000)

    # direct lookup still works with the longer id format
    target = Enum.at(events, 99)
    assert {:ok, %Event{data: %{t: 100}}} = EventLog.fetch_event(target.id)
  end
end
