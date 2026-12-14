defmodule WorldModels.Regressions.Issue336IndexedScansTest do
  @moduledoc """
  #336 -- an agent-scoped `limit` query read the agent's whole history, listing the
  distinct agents and filtering for a rare equation scanned the whole log. The log now
  has an agent/equation index; cost is asserted with the calling process's reductions.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [336]

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Index, Setup, Writer}

  @n 12_000

  setup do
    :ok = Setup.ensure_schema!()
    start_supervised!(Writer)

    for i <- 1..@n do
      EventLog.append(
        Event.new(
          type: "equation.evaluated",
          ts_usec: i * 10,
          provenance: %{
            agent_id: "agent-#{rem(i, 3)}",
            spec_id: "spec-#{rem(i, 3)}",
            equation_id: if(i == 7, do: "eq_rare", else: "eq_common")
          },
          data: %{i: i}
        )
      )
    end

    :ok = Writer.flush()
    :ok
  end

  defp cost(fun) do
    {:reductions, a} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, b} = Process.info(self(), :reductions)
    {result, b - a}
  end

  test "limited agent and equation queries cost the page, not the history" do
    {all, full} = cost(fn -> EventLog.query(agent_id: "agent-0") end)
    assert length(all) == div(@n, 3)

    {newest, c} = cost(fn -> EventLog.query(agent_id: "agent-0", order: :desc, limit: 10) end)
    assert Enum.map(newest, & &1.data.i) == Enum.map(0..9, &(@n - 3 * &1))
    assert c * 20 < full

    {oldest, c} = cost(fn -> EventLog.query(agent_id: "agent-1", order: :asc, limit: 3) end)
    assert Enum.map(oldest, & &1.data.i) == [1, 4, 7]
    assert c * 20 < full

    {rare, c} = cost(fn -> EventLog.query(equation_id: "eq_rare", order: :desc, limit: 100) end)
    assert Enum.map(rare, & &1.data.i) == [7]
    assert c * 20 < full

    bounded = EventLog.query(agent_id: "agent-0", from_ts: 60, to_ts: 150, order: :desc, limit: 2)
    assert Enum.map(bounded, & &1.data.i) == [15, 12]
  end

  test "agents_seen is proportional to the number of agents" do
    {_, full} = cost(fn -> EventLog.query([]) end)
    {seen, c} = cost(fn -> EventLog.agents_seen() end)

    assert [{"agent-0", "spec-0", t0}, {"agent-2", "spec-2", t2}, {"agent-1", "spec-1", t1}] =
             seen

    assert {t0, t2, t1} == {@n * 10, (@n - 1) * 10, (@n - 2) * 10}
    assert c * 10 < full
  end

  test "purge and retention keep the index consistent, and backfill rebuilds it" do
    size = fn -> :mnesia.table_info(Index.table(), :size) end
    # one agent row per event plus one equation row per event
    assert size.() == @n * 2

    :ok = EventLog.purge("agent-1")
    assert size.() == div(@n, 3) * 2 * 2
    assert EventLog.query(agent_id: "agent-1", limit: 5) == []
    refute Enum.any?(EventLog.agents_seen(), &(elem(&1, 0) == "agent-1"))

    :ok = EventLog.purge_older_than(60_000)
    assert size.() == 2 * EventLog.count()

    before = size.()
    {:atomic, :ok} = :mnesia.clear_table(Index.table())
    assert EventLog.agents_seen() == []
    :ok = Index.backfill()
    assert size.() == before
    assert length(EventLog.agents_seen()) == 2
  end
end
