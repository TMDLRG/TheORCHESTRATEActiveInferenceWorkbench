defmodule WorldModels.EventLog.Writer do
  @moduledoc """
  Async batching writer for `WorldModels.EventLog`.

  The hot path in heavy multi-bird Active Inference runs fires ~150
  `equation.evaluated` spans per `Plan` action; doing one
  `:mnesia.transaction/1` per event turned a 2-Resonant-bird Meadow
  step into a 60–80s wait under dev-mode telemetry. This GenServer
  accepts events via `cast`, queues them in-memory, and flushes the
  queue as a single batched Mnesia transaction on either:

    * a 50 ms heartbeat (so even sparse events land within an audit
      window), or
    * a 200-event high-watermark (so bursty workloads can't unbounded
      the queue).

  ## Durability contract (issue #72)

    * A batch that fails to persist (Mnesia stopped, table locked, aborted
      transaction) is **kept** and retried on the next heartbeat; it is never
      silently discarded.
    * `flush/0` returns `:ok` only when nothing is left queued; otherwise
      `{:error, :persistence_unavailable}`.
    * Memory is bounded. The retry queue holds at most `:writer_max_queue`
      events (app env `:world_models`, default 50_000) and the process mailbox at
      most `:writer_max_mailbox` (default 20_000). When a bound is exceeded the
      overflow is **shed and counted** (`stats/0` → `:dropped`, plus a logged
      warning) rather than growing without limit.
    * On a hard BEAM crash we still lose at most the un-flushed batch (the
      table is `disc_copies`, no per-write fsync).

  Falls back to a direct synchronous write if the writer isn't started
  (e.g. tests that opt out via `:auto_start_event_log`).
  """

  use GenServer

  require Logger

  alias WorldModels.{Bus, Event}
  alias WorldModels.EventLog.{Index, Setup}

  @table Setup.table()
  @flush_interval_ms 50
  @flush_threshold 200
  @default_max_queue 50_000
  @default_max_mailbox 20_000
  @counter_key {__MODULE__, :dropped}

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts) do
    GenServer.start_link(__MODULE__, [], name: __MODULE__)
  end

  @doc """
  Enqueue an event for asynchronous batched persistence + bus broadcast.
  Returns `:ok` immediately. Falls back to synchronous write if the
  writer process is not running. If the writer's mailbox is at its bound the
  event is shed and counted (see `stats/0`).
  """
  @spec append(Event.t()) :: :ok
  def append(%Event{} = e) do
    case Process.whereis(__MODULE__) do
      nil ->
        sync_write(e)

      pid ->
        if mailbox_full?(pid), do: note_dropped(1), else: GenServer.cast(pid, {:append, e})
        :ok
    end
  end

  @doc """
  Force-flush the queue. Returns `:ok` only when every queued event has been
  persisted and the transaction log synced to disk (it survives a hard crash), `{:error, :persistence_unavailable}` when some are still pending
  (they stay queued and are retried).
  """
  @spec flush() :: :ok | {:error, :persistence_unavailable}
  def flush do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      _ -> GenServer.call(__MODULE__, :flush, 30_000)
    end
  end

  @doc """
  Writer counters: `:queued` (events awaiting persistence), `:dropped` (events
  shed because a bound was exceeded, since the writer started) and `:failures`
  (consecutive failed flushes).
  """
  @spec stats() :: %{queued: non_neg_integer(), dropped: non_neg_integer(), failures: integer()}
  def stats do
    case Process.whereis(__MODULE__) do
      nil -> %{queued: 0, dropped: dropped_count(), failures: 0}
      _ -> GenServer.call(__MODULE__, :stats)
    end
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    :persistent_term.put(@counter_key, :counters.new(1, [:atomics]))
    schedule_flush()
    {:ok, %{queue: [], count: 0, failures: 0}}
  end

  @impl true
  def handle_cast({:append, event}, state) do
    state = enqueue(state, event)

    # While persistence is failing, wait for the heartbeat instead of running a
    # doomed transaction on every cast.
    if state.count >= @flush_threshold and state.failures == 0 do
      {_result, state} = flush_state(state)
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_call(:flush, _from, state) do
    case flush_state(state) do
      # Issue #335: a committed transaction can still sit in disk_log buffers, so a hard
      # crash lost acknowledged events. `:ok` means the log is synced to disk. This also
      # covers batches the heartbeat already committed.
      {:ok, state} -> {:reply, sync_log(), state}
      {:error, state} -> {:reply, {:error, :persistence_unavailable}, state}
    end
  end

  def handle_call(:stats, _from, state) do
    {:reply, %{queued: state.count, dropped: dropped_count(), failures: state.failures}, state}
  end

  @impl true
  def handle_info(:flush, state) do
    schedule_flush()
    {_result, state} = flush_state(state)
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    _ = flush_state(state)
    :ok
  end

  defp schedule_flush do
    Process.send_after(self(), :flush, @flush_interval_ms)
  end

  defp enqueue(%{queue: queue, count: count} = state, event) do
    max = max_queue()

    if count >= max do
      # Shed the oldest event (the tail of the reversed queue is the oldest).
      note_dropped(1)
      %{state | queue: [event | Enum.take(queue, max - 1)], count: max}
    else
      %{state | queue: [event | queue], count: count + 1}
    end
  end

  # Empty batch — no-op.
  defp flush_state(%{queue: []} = state), do: {:ok, %{state | failures: 0}}

  defp flush_state(%{queue: reversed_events} = state) do
    # Restore chronological order — append/1 prepends.
    events = Enum.reverse(reversed_events)

    case persist(events) do
      :ok ->
        if state.failures > 0,
          do: Logger.info("EventLog writer recovered; persisted #{state.count} queued events")

        broadcast(events)
        {:ok, %{state | queue: [], count: 0, failures: 0}}

      {:error, reason} ->
        if state.failures == 0 or rem(state.failures, 100) == 0 do
          Logger.error(
            "EventLog writer cannot persist #{state.count} events (#{inspect(reason)}); " <>
              "keeping them queued for retry"
          )
        end

        {:error, %{state | failures: state.failures + 1}}
    end
  end

  defp sync_log do
    case :mnesia.sync_log() do
      :ok -> :ok
      {:error, _} -> {:error, :persistence_unavailable}
    end
  catch
    :exit, _ -> {:error, :persistence_unavailable}
  end

  # One Mnesia transaction for the whole batch — amortises log-write
  # overhead across N events instead of paying it per event.
  defp persist(events) do
    records = Enum.map(events, &to_record/1)

    write = fn ->
      Enum.each(records, fn record ->
        :mnesia.write(record)
        Enum.each(Index.records(record), &:mnesia.write/1)
      end)
    end

    case :mnesia.transaction(write) do
      {:atomic, :ok} -> :ok
      {:aborted, reason} -> {:error, reason}
    end
  rescue
    e -> {:error, e}
  catch
    :exit, reason -> {:error, reason}
  end

  defp broadcast(events) do
    if Bus.running?() do
      Enum.each(events, &Bus.broadcast/1)
    end

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  defp sync_write(%Event{} = e) do
    case persist([e]) do
      :ok ->
        broadcast([e])
        :ok

      {:error, reason} ->
        note_dropped(1)
        Logger.error("EventLog could not persist event #{e.id} (#{inspect(reason)})")
        :ok
    end
  end

  defp to_record(%Event{} = e) do
    p = e.provenance || %{}

    {@table, {e.ts_usec, e.id}, Map.get(p, :agent_id), e.type, Map.get(p, :spec_id),
     Map.get(p, :world_run_id), e}
  end

  # -- Bounds / counters ----------------------------------------------------

  defp max_queue, do: Application.get_env(:world_models, :writer_max_queue, @default_max_queue)

  defp max_mailbox,
    do: Application.get_env(:world_models, :writer_max_mailbox, @default_max_mailbox)

  defp mailbox_full?(pid) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, n} -> n >= max_mailbox()
      nil -> false
    end
  end

  defp note_dropped(n) do
    case :persistent_term.get(@counter_key, nil) do
      nil ->
        :ok

      ref ->
        :counters.add(ref, 1, n)
        total = :counters.get(ref, 1)

        if total == 1 or rem(total, 1_000) == 0,
          do: Logger.warning("EventLog writer shed events (#{total} dropped so far)")
    end

    :ok
  end

  defp dropped_count do
    case :persistent_term.get(@counter_key, nil) do
      nil -> 0
      ref -> :counters.get(ref, 1)
    end
  end
end
