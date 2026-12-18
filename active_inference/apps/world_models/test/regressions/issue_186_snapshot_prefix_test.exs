defmodule WorldModels.Regressions.Issue186SnapshotPrefixTest do
  @moduledoc """
  Issue #186 — `snapshot_at/2` walked the WHOLE log's key range (every agent's
  rows) when the timestamp fell in the first half of the log's time span, and
  read and re-sorted the agent's full history otherwise. It now walks the
  agent's own index up to the timestamp, so its cost is the agent's own prefix.

  Cost is the calling process's reduction count (the Mnesia reads run
  in-process), never wall-clock time.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [186]

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  @agents 20
  @n 12_000
  # agent-0 owns every 20th event: 600 of the 12,000.
  @own div(@n, @agents)

  setup do
    :ok = Setup.ensure_schema!()
    start_supervised!(Writer)

    for i <- 1..@n do
      EventLog.append(
        Event.new(
          type: "agent.planned",
          ts_usec: i * 10,
          provenance: %{agent_id: "agent-#{rem(i, @agents)}"},
          data: %{i: i, f: [0.0], g: [0.0], policy_posterior: [1.0]}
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

  # The snapshot at `fraction` of the log's span and its cost; agent-0's own
  # events up to there number `fraction * @own`.
  defp snapshot(fraction) do
    ts = round(@n * 10 * fraction)
    {snap, cost} = reductions(fn -> EventLog.snapshot_at("agent-0", ts) end)
    assert length(snap.events) == div(ts, 10 * @agents)
    assert Enum.all?(snap.events, &(&1.provenance.agent_id == "agent-0" and &1.ts_usec <= ts))
    assert snap.events == Enum.sort_by(snap.events, & &1.ts_usec)
    cost
  end

  test "snapshot_at costs the agent's own prefix: early, middle and late timestamps" do
    # Warm up code paths so the first measured call pays no loading cost.
    _ = EventLog.snapshot_at("agent-0", 100)

    early = snapshot(0.05)
    middle = snapshot(0.4)
    late = snapshot(0.7)
    latest = snapshot(1.0)

    # Proportional to the agent's own prefix (30, 240, 420 and 600 events).
    # Before: a first-half timestamp walked every agent's rows up to it (20 times
    # the prefix: the middle one cost several times the latest), and a second-half
    # one read the agent's whole history (the late one cost as much as the latest).
    assert early * 8 < latest
    assert middle < latest * 0.6
    assert late < latest * 0.85
    assert early < middle and middle < late and late < latest

    # ...and not the log's: reading all 12,000 events costs many times the
    # agent's 600.
    {all, all_cost} = reductions(fn -> EventLog.query([]) end)
    assert length(all) == @n
    assert latest * 4 < all_cost

    assert @own == 600
  end
end
