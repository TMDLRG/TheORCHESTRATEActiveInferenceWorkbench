defmodule WorldModels.EventLog.Buffer do
  @moduledoc """
  Owns the event-log write buffer: a public ETS table of `{seq, event}` in append
  order (issue #72).

  The table belongs to this small process, not to `WorldModels.EventLog.Writer`,
  so a writer that is killed or crashes does not take the waiting events with it;
  the restarted writer persists them. This process does nothing else.

  ## Loss counters

  The event log's loss counters live here, in `:persistent_term`, so they survive
  this process and the writer: events dropped (cumulative), drops already reported
  by `Writer.flush/0`, and events in the buffer. When this process dies (killed, or
  its supervisor gives up after too many writer restarts) the table and the events
  in it go with it. The next start finds the buffer count above zero and counts
  those events as dropped, so they are reported like shed events (issue #72). A
  hard VM crash takes the counters too: that loss cannot be counted.
  """
  use GenServer

  require Logger

  @table :world_models_event_buffer
  @counters_key {__MODULE__, :loss_counters}
  @dropped 1
  @reported 2
  @pending 3

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init(_) do
    ref = counters()

    if :ets.whereis(@table) == :undefined do
      count_lost(ref)
      :ets.new(@table, [:ordered_set, :public, :named_table, write_concurrency: true])
    end

    {:ok, nil}
  end

  # A new table: whatever the buffer count still holds was in a table that died with
  # its owner. Count it as dropped; flush/0 reports it. With nothing lost this is a
  # fresh start, and flush/0 reports only drops from here on (earlier ones stay in
  # the cumulative count that `Writer.stats/0` shows).
  defp count_lost(ref) do
    case :counters.get(ref, @pending) do
      lost when lost > 0 ->
        :counters.sub(ref, @pending, lost)
        :counters.add(ref, @dropped, lost)

        Logger.warning(
          "EventLog buffer was lost with #{lost} events not yet persisted " <>
            "(its owner died); counted as dropped"
        )

      lost ->
        :counters.sub(ref, @pending, lost)
        :counters.put(ref, @reported, :counters.get(ref, @dropped))
    end
  end

  @doc """
  The loss counters (created on first use): 1 dropped, 2 reported, 3 in the buffer.
  """
  @spec counters() :: :counters.counters_ref()
  def counters do
    case :persistent_term.get(@counters_key, nil) do
      nil ->
        ref = :counters.new(3, [:atomics])
        :persistent_term.put(@counters_key, ref)
        ref

      ref ->
        ref
    end
  end

  @doc "Count `n` dropped events; returns the cumulative total."
  @spec note_dropped(pos_integer()) :: non_neg_integer()
  def note_dropped(n) do
    ref = counters()
    :counters.add(ref, @dropped, n)
    :counters.get(ref, @dropped)
  end

  @doc "Events dropped so far (cumulative; survives the writer and this process)."
  @spec dropped() :: non_neg_integer()
  def dropped, do: :counters.get(counters(), @dropped)

  @doc "Drops not yet reported by `Writer.flush/0`, now marked reported."
  @spec take_unreported() :: non_neg_integer()
  def take_unreported do
    ref = counters()

    case :counters.get(ref, @dropped) - :counters.get(ref, @reported) do
      n when n > 0 ->
        :counters.add(ref, @reported, n)
        n

      _ ->
        0
    end
  end

  @doc "Events put in the buffer and not yet removed, as counted (see the moduledoc)."
  @spec pending() :: integer()
  def pending, do: :counters.get(counters(), @pending)

  @doc "The buffer table's name."
  @spec table() :: atom()
  def table, do: @table

  @doc "Whether the buffer exists (its owner is running)."
  @spec ready?() :: boolean()
  def ready?, do: :ets.whereis(@table) != :undefined

  @doc "Events waiting in the buffer."
  @spec size() :: non_neg_integer()
  def size do
    case :ets.info(@table, :size) do
      :undefined -> 0
      n -> n
    end
  end

  @doc """
  Add an event at the end; returns `{:ok, new_size}`, or `:error` when the table is
  gone (its owner died between the caller's check and the insert).
  """
  @spec put(term()) :: {:ok, non_neg_integer()} | :error
  def put(event) do
    :ets.insert(@table, {:erlang.unique_integer([:monotonic, :positive]), event})
    :counters.add(counters(), @pending, 1)
    {:ok, size()}
  rescue
    ArgumentError -> :error
  end

  @doc "Up to `n` oldest `{seq, event}` entries, oldest first."
  @spec oldest(pos_integer()) :: [{integer(), term()}]
  def oldest(n) do
    case :ets.select(@table, [{:_, [], [:"$_"]}], n) do
      {entries, _continuation} -> entries
      :"$end_of_table" -> []
    end
  rescue
    ArgumentError -> []
  end

  @doc "Remove entries (after they were persisted)."
  @spec delete([{integer(), term()}]) :: :ok
  def delete(entries) do
    Enum.each(entries, fn {seq, _} -> :ets.delete(@table, seq) end)
    :counters.sub(counters(), @pending, length(entries))
  end
end
