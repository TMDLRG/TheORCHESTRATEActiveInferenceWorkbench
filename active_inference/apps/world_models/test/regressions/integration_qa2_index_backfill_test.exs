defmodule WorldModels.Regressions.IntegrationQa2IndexBackfillTest do
  @moduledoc """
  The event index of a log that predates it is built once, at boot, in several
  transactions. It was skipped as soon as the index held any row, so a boot that was
  interrupted half-way -- or a run of an older version in between, which writes events
  without index rows -- left those events out of every limited agent and equation query,
  and their agents out of the Glass list, for good.
  """
  use WorldModels.MnesiaCase, async: false

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Index, Setup}

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
  end

  # As an older version wrote them: the event without its index rows.
  defp old_event(n) do
    e =
      Event.new(%{
        type: "agent.planned",
        provenance: %{agent_id: "agent-#{n}", equation_id: "eq-#{n}"},
        data: %{n: n}
      })

    record = {Setup.table(), {e.ts_usec, e.id}, "agent-#{n}", e.type, nil, nil, e}
    :ok = :mnesia.dirty_write(record)
    record
  end

  defp agents, do: EventLog.agents_seen() |> Enum.map(&elem(&1, 0)) |> Enum.sort()

  test "an interrupted build is finished at the next start" do
    records = for n <- 1..6, do: old_event(n)
    # What the first of several transactions had written when the node went down.
    for r <- Enum.take(records, 2), row <- Index.records(r), do: :mnesia.dirty_write(row)

    :ok = Setup.ensure_schema!()

    assert agents() == for(n <- 1..6, do: "agent-#{n}")
    for n <- 1..6, do: assert([_] = EventLog.query(equation_id: "eq-#{n}", limit: 5))
  end

  test "events written by an older version after the build are indexed at the next start" do
    old_event(1)
    :ok = Setup.ensure_schema!()
    assert agents() == ["agent-1"]

    old_event(2)
    :ok = Setup.ensure_schema!()
    assert agents() == ["agent-1", "agent-2"]
  end

  test "a complete index is not built again" do
    [old, _newest] = for n <- 1..2, do: old_event(n)
    :ok = Setup.ensure_schema!()
    # Stands for the work of a build: it would put this row back.
    [{table, key, _} | _] = Index.records(old)
    :mnesia.dirty_delete(table, key)

    :ok = Setup.ensure_schema!()
    assert :mnesia.dirty_read(table, key) == []
  end
end
