defmodule WorldModels.Regressions.Issue122And186EventLogQueryTest do
  @moduledoc """
  Issues #122 / #186 — `EventLog.query/1` applied `:limit` only after a full scan
  + sort, `fetch_event/1` scanned the whole log, and `snapshot_at/2` read/sorted
  the whole history regardless of the requested timestamp.

  Cost is asserted with the calling process's reduction counter (the Mnesia
  reads run in-process), comparing against the cost of the full read, so the
  test does not depend on wall-clock speed.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [122, 186]

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  @n 12_000

  setup do
    :ok = Setup.ensure_schema!()
    start_supervised!(Writer)

    for i <- 1..@n do
      EventLog.append(
        Event.new(
          type: if(rem(i, 3) == 0, do: "agent.planned", else: "world.observation"),
          ts_usec: i * 10,
          provenance: %{agent_id: "agent-#{rem(i, 2)}", spec_id: "spec-1"},
          data: %{i: i}
        )
      )
    end

    :ok = Writer.flush()
    :ok
  end

  defp reductions(fun) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, later} = Process.info(self(), :reductions)
    {result, later - before}
  end

  test "limit is applied during the range walk, not after a full scan" do
    {full, full_cost} = reductions(fn -> EventLog.query([]) end)
    assert length(full) == @n

    {asc, asc_cost} = reductions(fn -> EventLog.query(order: :asc, limit: 10) end)
    assert Enum.map(asc, & &1.data.i) == Enum.to_list(1..10)
    assert asc_cost * 20 < full_cost

    {desc, desc_cost} = reductions(fn -> EventLog.query(order: :desc, limit: 10) end)
    assert Enum.map(desc, & &1.data.i) == Enum.to_list(@n..(@n - 9)//-1)
    assert desc_cost * 20 < full_cost

    {typed, typed_cost} =
      reductions(fn -> EventLog.query(type: "agent.planned", order: :desc, limit: 5) end)

    assert Enum.map(typed, & &1.data.i) == [12_000, 11_997, 11_994, 11_991, 11_988]
    assert typed_cost * 20 < full_cost
  end

  test "time-bounded queries return the same rows as a naive filter" do
    expected =
      for i <- 1..@n, i * 10 >= 5_000, i * 10 <= 5_100, do: i

    got = EventLog.query(from_ts: 5_000, to_ts: 5_100, order: :asc)
    assert Enum.map(got, & &1.data.i) == expected

    got_desc = EventLog.query(from_ts: 5_000, to_ts: 5_100, order: :desc, limit: 3)
    assert Enum.map(got_desc, & &1.data.i) == expected |> Enum.reverse() |> Enum.take(3)

    got_agent =
      EventLog.query(agent_id: "agent-1", from_ts: 5_000, to_ts: 5_100, order: :asc, limit: 4)

    assert Enum.all?(got_agent, &(&1.provenance.agent_id == "agent-1"))
    assert length(got_agent) == 4
  end

  test "fetch_event resolves a generated id by direct key lookup" do
    [target] = EventLog.query(order: :desc, limit: 1)
    {full_scan, full_cost} = reductions(fn -> EventLog.query([]) end)
    assert length(full_scan) == @n

    {result, cost} = reductions(fn -> EventLog.fetch_event(target.id) end)
    assert {:ok, %Event{id: id}} = result
    assert id == target.id
    assert cost * 50 < full_cost
  end

  test "fetch_event still finds events whose id carries no timestamp (legacy ids)" do
    legacy = Event.new(id: "legacy-id-1", type: "x", ts_usec: 77, provenance: %{agent_id: "z"})
    :ok = EventLog.append(legacy)
    :ok = Writer.flush()

    assert {:ok, %Event{id: "legacy-id-1"}} = EventLog.fetch_event("legacy-id-1")
    assert :error = EventLog.fetch_event("no-such-id")
  end

  test "snapshot_at to an early timestamp costs far less than to the latest" do
    {early, early_cost} = reductions(fn -> EventLog.snapshot_at("agent-1", 100) end)
    {late, late_cost} = reductions(fn -> EventLog.snapshot_at("agent-1", @n * 10) end)

    assert Enum.all?(early.events, &(&1.ts_usec <= 100))
    assert length(late.events) == div(@n, 2)
    assert early.events == Enum.sort_by(early.events, & &1.ts_usec)
    assert early_cost * 5 < late_cost
  end
end
