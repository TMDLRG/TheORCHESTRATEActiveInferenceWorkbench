defmodule WorldModels.EventLog.Buffer do
  @moduledoc """
  Owns the event-log write buffer: a public ETS table of `{seq, event}` in append
  order (issue #72).

  The table belongs to this small process, not to `WorldModels.EventLog.Writer`,
  so a writer that is killed or crashes does not take the waiting events with it;
  the restarted writer persists them. This process does nothing else.
  """
  use GenServer

  @table :world_models_event_buffer

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init(_) do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [:ordered_set, :public, :named_table, write_concurrency: true])
    end

    {:ok, nil}
  end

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

  @doc "Add an event at the end; returns the new size."
  @spec put(term()) :: non_neg_integer()
  def put(event) do
    :ets.insert(@table, {:erlang.unique_integer([:monotonic, :positive]), event})
    size()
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
  end
end
