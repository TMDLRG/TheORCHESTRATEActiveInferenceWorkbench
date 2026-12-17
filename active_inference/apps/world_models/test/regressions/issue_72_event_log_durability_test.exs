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

    # #72 leftover: when the writer was killed, everything waiting in it vanished and
    # the restarted writer answered :ok with dropped 0.
    test "a killed writer loses no waiting events, and flush only says :ok once they are stored" do
      %{dropped: dropped_before} = Writer.stats()
      pid = Process.whereis(Writer)
      {:dictionary, dict} = Process.info(pid, :dictionary)
      [sup | _] = Keyword.fetch!(dict, :"$ancestors")
      :sys.suspend(pid)

      for i <- 1..5_000, do: EventLog.append(event("a-72k", i))

      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
      # The supervisor handles the exit before this call, so the writer is back.
      _ = Supervisor.which_children(sup)
      refute Process.whereis(Writer) in [nil, pid]

      assert :ok = Writer.flush()
      assert length(EventLog.query(agent_id: "a-72k")) == 5_000
      # The drop counter is cumulative (it survives writer restarts): nothing was added.
      assert %{dropped: ^dropped_before} = Writer.stats()
    end

    test "the buffer is bounded; shed events are counted and flush reports them once" do
      Application.put_env(:world_models, :writer_max_queue, 50)
      on_exit(fn -> Application.delete_env(:world_models, :writer_max_queue) end)

      %{dropped: dropped_before} = Writer.stats()
      pid = Process.whereis(Writer)
      :sys.suspend(pid)

      for i <- 1..500, do: EventLog.append(event("a-72b", i))

      assert WorldModels.EventLog.Buffer.size() <= 50
      {:message_queue_len, len} = Process.info(pid, :message_queue_len)
      assert len <= 10

      :sys.resume(pid)
      assert {:error, {:dropped, 450}} = Writer.flush()
      assert :ok = Writer.flush()

      %{dropped: dropped_after} = Writer.stats()
      dropped = dropped_after - dropped_before
      assert dropped == 450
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
