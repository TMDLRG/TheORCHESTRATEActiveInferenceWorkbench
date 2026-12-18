defmodule WorldModels.EventLog.Writer do
  @moduledoc """
  Async batching writer for `WorldModels.EventLog`.

  The hot path in heavy multi-bird Active Inference runs fires ~150
  `equation.evaluated` spans per `Plan` action; doing one
  `:mnesia.transaction/1` per event turned a 2-Resonant-bird Meadow
  step into a 60–80s wait under dev-mode telemetry. `append/1`
  puts each event in a buffer, and this GenServer flushes the buffer as
  a single batched Mnesia transaction on either:

    * a 50 ms heartbeat (so even sparse events land within an audit
      window), or
    * a 200-event high-watermark (so bursty workloads can't unbounded
      the queue).

  ## Durability contract (issue #72)

    * The buffer is an ETS table owned by `WorldModels.EventLog.Buffer`, not by
      this process. If the writer is killed, the events waiting in it are still
      there and the restarted writer persists them (they used to vanish, with no
      record, while the next `flush/0` said `:ok`). `start_link/1` starts both
      under a `:rest_for_one` supervisor.
    * An event leaves the buffer only after the transaction that wrote it
      committed. A batch that fails to persist (Mnesia stopped, table locked,
      aborted transaction) stays and is retried on the next heartbeat.
    * `flush/0` returns `:ok` only when nothing is left in the buffer and nothing
      was dropped since the last `flush/0`; otherwise
      `{:error, :persistence_unavailable}` (events still waiting),
      `{:error, {:dropped, n}}` (n events dropped since the last flush; reported
      once) or `{:error, :writer_unavailable}` (no writer answers: between a crash
      and its restart, or it died during the call; it cannot know whether the
      events are stored).
    * Memory is bounded. The buffer holds at most `:writer_max_queue` events (app
      env `:world_models`, default 50_000). Beyond that new events are **shed and
      counted** (`stats/0` -> `:dropped`, plus a logged warning). `append/1` sends
      no message per event, so the writer's mailbox cannot grow with the load.
    * Losses that can be counted are counted as dropped and reported the same way
      (`stats/0`, a logged warning, the next `flush/0`): events shed at the bound;
      an append that found no buffer table (its owner died mid-call); a synchronous
      write that failed; and the events in the buffer when its owner dies (killed,
      or this supervisor giving up after more than 3 writer restarts in 5 s): the
      next buffer start counts them (`WorldModels.EventLog.Buffer`). An event
      committed in the instant before the buffer died can be counted as lost too.
    * Not counted: a hard VM crash loses what was in the buffer (it is in memory)
      and what was committed but not yet synced (`flush/0` syncs), and it takes the
      counters with it, so that loss cannot be counted or reported.

  Falls back to a direct synchronous write if the writer isn't started
  (e.g. tests that opt out via `:auto_start_event_log`). A write that fails there
  is counted as dropped.
  """

  use GenServer

  require Logger

  alias WorldModels.{Bus, Event}
  alias WorldModels.EventLog.{Buffer, Index, Setup}

  @table Setup.table()
  @flush_interval_ms 50
  @flush_threshold 200
  @batch 5_000
  @default_max_queue 50_000

  @doc """
  Child spec: a `:rest_for_one` supervisor of `WorldModels.EventLog.Buffer` (owns
  the buffer table) and this writer, so a writer restart keeps the buffer.
  """
  def child_spec(opts) do
    %{id: __MODULE__, type: :supervisor, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "Start the buffer owner and the writer (see `child_spec/1`)."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    writer = %{
      id: :writer,
      start: {GenServer, :start_link, [__MODULE__, opts, [name: __MODULE__]]}
    }

    Supervisor.start_link([Buffer, writer],
      strategy: :rest_for_one,
      name: WorldModels.EventLog.WriterSup
    )
  end

  @doc """
  Buffer an event for asynchronous batched persistence + bus broadcast.
  Returns `:ok` immediately. Falls back to a synchronous write if the buffer
  does not exist (writer not started). If the buffer is at its bound the event
  is shed and counted (see `stats/0`).
  """
  @spec append(Event.t()) :: :ok
  def append(%Event{} = e) do
    if Buffer.ready?() do
      if Buffer.size() >= max_queue() do
        note_dropped(1)
      else
        case Buffer.put(e) do
          {:ok, size} -> if rem(size, @flush_threshold) == 0, do: kick()
          # The table's owner died after `ready?/0`: the event has nowhere to go.
          :error -> note_dropped(1)
        end
      end

      :ok
    else
      sync_write(e)
    end
  end

  @doc """
  Persist everything in the buffer. Returns `:ok` only when every buffered event
  has been persisted, the transaction log synced to disk (it survives a hard
  crash) and nothing was dropped since the last call; `{:error, :persistence_unavailable}`
  when some are still waiting (they stay buffered and are retried);
  `{:error, {:dropped, n}}` when `n` events were dropped since the last call.

  `{:error, :writer_unavailable}` when no writer answers but a buffer exists or
  had events (between a writer crash and its restart, issue #72), or the writer
  died or did not answer within 30 s during the call: whether the events are
  stored is not known then. With no writer and no buffer (synchronous mode, see
  the moduledoc) nothing waits: `:ok`, or `{:error, {:dropped, n}}` for failed
  synchronous writes.
  """
  @spec flush() ::
          :ok
          | {:error, :persistence_unavailable | :writer_unavailable | {:dropped, pos_integer()}}
  def flush do
    case Process.whereis(__MODULE__) do
      nil -> flush_without_writer()
      pid -> call_flush(pid)
    end
  end

  # No writer registered. A buffer that exists (or a count of events in one that
  # died) means a restart is under way: the events may or may not be stored.
  defp flush_without_writer do
    if Buffer.ready?() or Buffer.pending() > 0 do
      {:error, :writer_unavailable}
    else
      case Buffer.take_unreported() do
        0 -> :ok
        n -> {:error, {:dropped, n}}
      end
    end
  end

  defp call_flush(pid) do
    GenServer.call(pid, :flush, 30_000)
  catch
    :exit, _ -> {:error, :writer_unavailable}
  end

  @doc """
  Writer counters: `:queued` (events awaiting persistence), `:dropped` (events
  dropped since the VM started: shed at the bound, or lost and counted, see the
  moduledoc) and `:failures` (consecutive failed flushes).
  """
  @spec stats() :: %{queued: non_neg_integer(), dropped: non_neg_integer(), failures: integer()}
  def stats do
    case Process.whereis(__MODULE__) do
      nil -> %{queued: Buffer.size(), dropped: Buffer.dropped(), failures: 0}
      _ -> GenServer.call(__MODULE__, :stats)
    end
  end

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)

    # The loss counters live in `Buffer` and survive a writer restart, the reported
    # count included: a restart forgets no loss (they used to be reset).
    if Buffer.size() > 0,
      do: Logger.info("EventLog writer started with #{Buffer.size()} buffered events to persist")

    schedule_flush()
    {:ok, %{failures: 0}}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    case flush_state(state) do
      # Issue #335: a committed transaction can still sit in disk_log buffers, so a hard
      # crash lost acknowledged events. `:ok` means the log is synced to disk. This also
      # covers batches the heartbeat already committed.
      {:ok, state} ->
        case Buffer.take_unreported() do
          0 -> {:reply, sync_log(), state}
          n -> {:reply, {:error, {:dropped, n}}, state}
        end

      {:error, state} ->
        {:reply, {:error, :persistence_unavailable}, state}
    end
  end

  def handle_call(:stats, _from, state) do
    {:reply, %{queued: Buffer.size(), dropped: Buffer.dropped(), failures: state.failures}, state}
  end

  @impl true
  def handle_info(:flush, state) do
    schedule_flush()
    {_result, state} = flush_state(state)
    {:noreply, state}
  end

  # While persistence is failing, wait for the heartbeat instead of running a
  # doomed transaction on every kick.
  def handle_info(:kick, %{failures: 0} = state) do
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

  defp kick do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      pid -> send(pid, :kick)
    end
  end

  # Persist the buffer oldest first, in batches; an entry is deleted only after the
  # transaction that wrote it has committed.
  defp flush_state(state) do
    case Buffer.oldest(@batch) do
      [] ->
        {:ok, %{state | failures: 0}}

      entries ->
        events = Enum.map(entries, &elem(&1, 1))

        case persist(events) do
          :ok ->
            if state.failures > 0,
              do:
                Logger.info(
                  "EventLog writer recovered; persisted #{length(events)} buffered events"
                )

            Buffer.delete(entries)
            broadcast(events)
            flush_state(%{state | failures: 0})

          {:error, reason} ->
            if state.failures == 0 or rem(state.failures, 100) == 0 do
              Logger.error(
                "EventLog writer cannot persist #{Buffer.size()} events (#{inspect(reason)}); " <>
                  "keeping them buffered for retry"
              )
            end

            {:error, %{state | failures: state.failures + 1}}
        end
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

  defp note_dropped(n) do
    total = Buffer.note_dropped(n)

    if total == n or div(total, 1_000) > div(total - n, 1_000),
      do: Logger.warning("EventLog writer dropped events (#{total} dropped so far)")

    :ok
  end
end
