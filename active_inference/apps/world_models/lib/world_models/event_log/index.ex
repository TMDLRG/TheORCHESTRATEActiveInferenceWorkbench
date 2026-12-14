defmodule WorldModels.EventLog.Index do
  @moduledoc """
  Secondary `ordered_set` index over the event log (issue #336): one row per event
  under `{:agent, agent_id, ts_usec, id}` and, when it carries one, under
  `{:equation, equation_id, ts_usec, id}`. Walking a prefix of it serves a limited
  agent/equation query in the size of the page, and lists the distinct agents in
  O(agents) instead of scanning the log.

  Index rows are written in the same Mnesia transaction as their event and removed
  with it; `backfill/0` builds it for a log written before it existed.
  """

  alias WorldModels.EventLog.Setup

  @table :world_models_event_index

  @doc "The index table name."
  @spec table() :: atom()
  def table, do: @table

  @doc "Attributes of the index table."
  @spec attributes() :: [atom()]
  def attributes, do: [:key, :present]

  @doc "Index records of one event-log record (`{table, {ts, id}, agent, _, _, _, event}`)."
  @spec records(tuple()) :: [tuple()]
  def records({_table, {ts, id}, agent_id, _type, _spec, _run, event}) do
    equation = Map.get(event.provenance || %{}, :equation_id)

    for {kind, value} <- [agent: agent_id, equation: equation], is_binary(value) do
      {@table, {kind, value, ts, id}, true}
    end
  end

  @doc "Delete the index rows of one event-log record. Must run where the record was read."
  @spec delete_for(tuple()) :: :ok
  def delete_for(record) do
    Enum.each(records(record), fn {@table, key, _} -> :mnesia.dirty_delete(@table, key) end)
  end

  @doc """
  Event keys `{ts, id}` under `{kind, value}`, walking from the oldest (`:asc`) or
  newest (`:desc`) end of the `from..to` range, folded with `fun` until it halts.
  """
  @spec reduce(
          :agent | :equation,
          String.t(),
          :asc | :desc,
          {integer() | nil, integer() | nil},
          acc,
          ({integer(), String.t()}, acc -> {:cont | :halt, acc})
        ) :: acc
        when acc: term()
  def reduce(kind, value, order, {from, to}, acc, fun) do
    start =
      case order do
        :asc -> :mnesia.dirty_next(@table, {kind, value, from || -1, ""})
        :desc -> :mnesia.dirty_prev(@table, upper(kind, value, to))
      end

    walk(start, kind, value, order, {from, to}, acc, fun)
  end

  # Just past `{kind, value, to, _}`; with no upper bound, past every `{kind, value, ...}`
  # key (an atom sorts above every integer timestamp).
  defp upper(kind, value, nil), do: {kind, value, :end, ""}
  defp upper(kind, value, to), do: {kind, value, to + 1, ""}

  defp walk({kind, value, ts, id} = key, kind, value, order, {from, to}, acc, fun) do
    if (order == :asc and to != nil and ts > to) or (order == :desc and from != nil and ts < from) do
      acc
    else
      case fun.({ts, id}, acc) do
        {:halt, acc} ->
          acc

        {:cont, acc} ->
          next =
            if order == :asc,
              do: :mnesia.dirty_next(@table, key),
              else: :mnesia.dirty_prev(@table, key)

          walk(next, kind, value, order, {from, to}, acc, fun)
      end
    end
  end

  defp walk(_other, _kind, _value, _order, _range, acc, _fun), do: acc

  @doc "Every indexed agent id with the key `{ts, id}` of its newest event."
  @spec agents() :: [{String.t(), {integer(), String.t()}}]
  def agents, do: agents(:mnesia.dirty_next(@table, {:agent, "", -1, ""}), [])

  defp agents({:agent, agent_id, _ts, _id}, acc) do
    past = {:agent, agent_id <> <<0>>, -1, ""}
    {:agent, ^agent_id, ts, id} = :mnesia.dirty_prev(@table, past)
    agents(:mnesia.dirty_next(@table, past), [{agent_id, {ts, id}} | acc])
  end

  defp agents(_end, acc), do: acc

  @doc """
  Build the index for an event log that predates it. A no-op once a build has finished,
  unless the newest event has no index rows: then an older version, which does not write
  them, has used the log since. A build that was interrupted is done again.
  """
  @spec backfill() :: :ok
  def backfill do
    if built?() and newest_indexed?() do
      :ok
    else
      :ok = index_from(:mnesia.dirty_first(Setup.table()), [])
      # Kept with the table's definition, on disk, once the last row is written.
      {:atomic, :ok} = :mnesia.write_table_property(@table, {:built, true})
      :ok
    end
  end

  defp built?, do: {:built, true} in :mnesia.table_info(@table, :user_properties)

  defp newest_indexed? do
    case :mnesia.dirty_last(Setup.table()) do
      :"$end_of_table" ->
        true

      key ->
        Setup.table()
        |> :mnesia.dirty_read(key)
        |> Enum.flat_map(&records/1)
        |> Enum.all?(fn {@table, row, _} -> :mnesia.dirty_read(@table, row) != [] end)
    end
  end

  defp index_from(:"$end_of_table", batch), do: write(batch)

  defp index_from(key, batch) do
    records = key |> then(&:mnesia.dirty_read(Setup.table(), &1)) |> Enum.flat_map(&records/1)
    batch = records ++ batch

    batch =
      if length(batch) >= 2_000 do
        write(batch)
        []
      else
        batch
      end

    index_from(:mnesia.dirty_next(Setup.table(), key), batch)
  end

  defp write(records) do
    {:atomic, :ok} = :mnesia.transaction(fn -> Enum.each(records, &:mnesia.write/1) end)
    :ok
  end
end
