defmodule WorldModels.Regressions.Issue72EventLogDurabilityTest do
  @moduledoc """
  Issue #72 — event-log boot timeout and async writer silently dropping events.

    * `Setup.wait_for_tables!/2` must tolerate a slow cold table load (retry,
      configurable) instead of raising a bare MatchError after a fixed 5 s.
    * `Writer.flush/0` must never answer `:ok` for events that were not
      persisted, must retain them for retry, and must bound its mailbox.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [72]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  describe "Setup.wait_for_tables!/2" do
    test "retries a timed-out load until the table is available" do
      {:ok, calls} = Agent.start_link(fn -> 0 end)

      waiter = fn _tables, _timeout ->
        n = Agent.get_and_update(calls, &{&1, &1 + 1})
        if n < 3, do: {:timeout, [:world_models_events]}, else: :ok
      end

      assert :ok =
               Setup.wait_for_tables!([:world_models_events],
                 timeout_ms: 10,
                 max_wait_ms: 1_000,
                 waiter: waiter
               )

      assert Agent.get(calls, & &1) == 4
    end

    test "raises a descriptive error once the configured max wait is exhausted" do
      waiter = fn _tables, _timeout -> {:timeout, [:world_models_events]} end

      assert_raise RuntimeError, ~r/world_models_events.*did not load/s, fn ->
        Setup.wait_for_tables!([:world_models_events],
          timeout_ms: 10,
          max_wait_ms: 30,
          waiter: waiter
        )
      end
    end
  end

  describe "Writer persistence guarantees" do
    setup do
      :ok = Setup.ensure_schema!()
      start_supervised!(Writer)
      :ok
    end

    test "flush/0 reports failure (and keeps the events) while Mnesia is down, then persists" do
      :stopped = :mnesia.stop()

      events = for i <- 1..5, do: event("a-72", i)
      Enum.each(events, &EventLog.append/1)

      assert {:error, :persistence_unavailable} = Writer.flush()
      assert %{queued: 5} = Writer.stats()

      :ok = :mnesia.start()

      :ok =
        Setup.wait_for_tables!([Setup.table(), WorldModels.EventLog.Index.table()],
          timeout_ms: 5_000
        )

      assert :ok = Writer.flush()
      assert %{queued: 0} = Writer.stats()
      assert length(EventLog.query(agent_id: "a-72")) == 5
    end

    test "the mailbox is bounded and shed events are counted, not silent" do
      Application.put_env(:world_models, :writer_max_mailbox, 50)
      on_exit(fn -> Application.delete_env(:world_models, :writer_max_mailbox) end)

      pid = Process.whereis(Writer)
      :sys.suspend(pid)

      for i <- 1..500, do: EventLog.append(event("a-72b", i))

      {:message_queue_len, len} = Process.info(pid, :message_queue_len)
      assert len <= 50

      :sys.resume(pid)
      assert :ok = Writer.flush()

      %{dropped: dropped} = Writer.stats()
      assert dropped >= 450
      assert length(EventLog.query(agent_id: "a-72b")) + dropped == 500
    end
  end

  defp event(agent_id, i) do
    Event.new(%{
      type: "t.72",
      ts_usec: 1_000 + i,
      provenance: %{agent_id: agent_id},
      data: %{i: i}
    })
  end
end
