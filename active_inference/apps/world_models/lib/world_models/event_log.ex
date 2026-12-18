defmodule WorldModels.EventLog do
  @moduledoc """
  Plan §8.5 + §10.6 — disk-durable append-only event log, Mnesia-backed.

  API is stateless and pushes directly through `:mnesia.dirty_*` for
  throughput. All writes also fan out onto `WorldModels.Bus`.
  """

  alias WorldModels.Event
  alias WorldModels.EventLog.{Index, Setup}

  @table Setup.table()

  @type filter ::
          {:agent_id, String.t()}
          | {:type, String.t()}
          | {:from_ts, integer()}
          | {:to_ts, integer()}
          | {:limit, pos_integer()}
          | {:order, :asc | :desc}
          | {:spec_id, String.t()}
          | {:world_run_id, String.t()}
          | {:equation_id, String.t()}

  @doc """
  Persist an event to Mnesia AND broadcast it on the bus. Returns `:ok`
  immediately — the actual disc-log write happens in a batched Mnesia
  transaction inside `WorldModels.EventLog.Writer`.

  Why async: the Active Inference `Plan` action fires ~150
  `equation.evaluated` telemetry spans per tick (one per
  `expected_free_energy` call × policies × bird). Per-event
  `:mnesia.transaction/1` cost dominated `Episode.step/1` wall time
  (60–80s for 2 Resonant birds). The writer batches up to 200 events
  per Mnesia transaction and flushes every 50 ms, amortising the log
  cost ~10-100×. Durability trade-off: a hard BEAM crash loses what is
  still buffered (normally under 50 ms of events; more while persistence
  is failing), and that loss cannot be counted (issue #72; the writer's
  moduledoc lists what is counted).

  Call-sites that need write-then-read consistency (tests, audit
  exports) can call `WorldModels.EventLog.Writer.flush/0` first.
  """
  @spec append(Event.t()) :: :ok
  def append(%Event{} = e) do
    WorldModels.EventLog.Writer.append(e)
  end

  @doc """
  Query by any combination of filters.

  Cost model (issues #122/#186) -- the table is an `ordered_set` keyed by
  `{ts_usec, id}`:

    * `:agent_id` uses the agent secondary index; the time bounds, remaining
      filters, ordering and `:limit` are applied on the record tuples **before**
      any event is returned, so only the requested page is materialised.
    * With a `:limit` and no `:agent_id`, the key range is walked in the
      requested direction and stops as soon as `:limit` rows match -- the cost
      is the page (plus skipped non-matching rows), not the table.
    * Without `:limit`, one `dirty_select` with the time/equality filters pushed
      into the match spec is used.
  """
  @spec query([filter()]) :: [Event.t()]
  def query(filters \\ []) do
    filters = Map.new(filters)
    order = Map.get(filters, :order, :asc)
    limit = Map.get(filters, :limit)

    rows =
      cond do
        # Issue #336: a limited agent or equation query walks the secondary index, so
        # it costs the page, not the agent's (or the log's) whole history.
        is_integer(limit) and limit > 0 and Map.has_key?(filters, :equation_id) ->
          indexed_walk(:equation, filters.equation_id, filters, order, limit)

        is_integer(limit) and limit > 0 and Map.has_key?(filters, :agent_id) ->
          indexed_walk(:agent, filters.agent_id, filters, order, limit)

        Map.has_key?(filters, :agent_id) ->
          @table
          |> :mnesia.dirty_index_read(Map.fetch!(filters, :agent_id), :agent_id)
          |> Enum.filter(&row_matches?(&1, filters))
          |> sort_rows(order)

        is_integer(limit) and limit > 0 ->
          walk(filters, order, limit)

        true ->
          @table
          |> :mnesia.dirty_select(select_spec(filters))
          |> Enum.filter(&row_matches?(&1, filters))
          |> sort_rows(order)
      end

    Enum.map(rows, &from_record/1)
  end

  @doc """
  Return every event for an agent with `ts_usec <= ts`, ordered ascending,
  plus a `:state` map reconstructed by folding the event stream.

  The folded state carries the latest seen `{f, g, policy_posterior,
  best_policy_index, chosen_action, obs_history_len, t, action,
  marginal_state_belief}` (the latter from `agent.perceived`, issue #186) plus
  the last observation channels and the `terminal?` flag -- enough for Glass
  Engine's timeline scrub to hydrate the state tree at any past ts.

  Rows after `ts` are discarded on the record key before any event is decoded,
  so scrubbing to an early timestamp is proportional to the prefix, not the
  agent's whole history.
  """
  @spec snapshot_at(String.t(), integer()) :: %{events: [Event.t()], state: map()}
  def snapshot_at(agent_id, ts_usec) when is_binary(agent_id) and is_integer(ts_usec) do
    events = prefix_events(agent_id, ts_usec)

    state = Enum.reduce(events, %{}, &fold_state/2)

    %{events: events, state: state}
  end

  @doc """
  One step of the `snapshot_at/2` fold: the state after `event`. Lets a viewer
  that follows the bus keep the reconstructed state current without re-reading
  the log (issue #70).
  """
  @spec fold_state(Event.t(), map()) :: map()
  def fold_state(%Event{} = e, acc) do
    case e.type do
      "agent.planned" ->
        Map.merge(
          acc,
          safe_take(e.data, [:f, :g, :policy_posterior, :best_policy_index, :chosen_action])
        )

      "agent.action_emitted" ->
        Map.merge(acc, safe_take(e.data, [:action, :t, :best_policy_index]))

      "agent.perceived" ->
        Map.merge(acc, safe_take(e.data, [:t, :obs_history_len, :marginal_state_belief]))

      "world.observation" ->
        Map.put(acc, :last_obs_channels, Map.get(e.data, :channels))

      "world.terminal" ->
        Map.put(acc, :terminal?, true)

      _ ->
        acc
    end
  end

  @doc """
  Every agent that appears in the log as `{agent_id, spec_id, last_ts_usec}`,
  most recently seen first. Skips through the agent index (issue #336): the cost is
  the number of agents, not the number of events. The spec id is taken from the
  agent's newest event that carries one (looking back a bounded number of events).
  """
  @spec agents_seen() :: [{String.t(), String.t() | nil, integer()}]
  def agents_seen do
    Index.agents()
    |> Enum.map(fn {agent_id, {ts, _id}} -> {agent_id, spec_of(agent_id), ts} end)
    |> Enum.sort_by(&elem(&1, 2), :desc)
  end

  @spec_lookback 200

  defp spec_of(agent_id) do
    {spec, _n} =
      Index.reduce(:agent, agent_id, :desc, {nil, nil}, {nil, 0}, fn key, {_, n} ->
        case :mnesia.dirty_read(@table, key) do
          [{@table, _, _, _, sid, _, _}] when is_binary(sid) -> {:halt, {sid, n}}
          _ when n >= @spec_lookback -> {:halt, {nil, n}}
          _ -> {:cont, {nil, n + 1}}
        end
      end)

    spec
  end

  @doc """
  Fetch a single event by its `id` (for /glass/signal/:id detail page).

  Generated ids embed their `ts_usec` (`WorldModels.Event.ts_from_id/1`), so the
  primary key `{ts_usec, id}` is rebuilt and read directly -- O(log n). Only ids
  without an embedded timestamp (legacy / caller-supplied) or a direct-lookup
  miss fall back to a table scan that decodes nothing but the match (issue #122).
  """
  @spec fetch_event(String.t()) :: {:ok, Event.t()} | :error
  def fetch_event(event_id) when is_binary(event_id) do
    with {:ok, ts} <- Event.ts_from_id(event_id),
         [{@table, _key, _aid, _type, _sid, _wid, %Event{} = e}] <-
           :mnesia.dirty_read(@table, {ts, event_id}) do
      {:ok, e}
    else
      _ -> scan_for_id(event_id)
    end
  end

  defp scan_for_id(event_id) do
    spec = [
      {
        {@table, {:_, :"$1"}, :_, :_, :_, :_, :"$2"},
        [{:==, :"$1", event_id}],
        [:"$2"]
      }
    ]

    case :mnesia.dirty_select(@table, spec) do
      [%Event{} = e | _] -> {:ok, e}
      _ -> :error
    end
  end

  # Events of one agent up to `ts_usec`, ascending. Picks the cheaper access path
  # from where `ts_usec` falls in the log's time span: an early timestamp walks
  # the (short) key-range prefix, a late one reads the agent's index.
  defp prefix_events(agent_id, ts_usec) do
    with {lo, _} <- :mnesia.dirty_first(@table),
         {hi, _} <- :mnesia.dirty_last(@table),
         true <- (ts_usec - lo) / max(hi - lo, 1) < 0.5 do
      filters = %{agent_id: agent_id, to_ts: ts_usec}

      filters
      |> walk(:asc, :infinity)
      |> Enum.map(&from_record/1)
    else
      _ -> query(agent_id: agent_id, to_ts: ts_usec)
    end
  end

  defp safe_take(map, keys) when is_map(map) do
    Enum.reduce(keys, %{}, fn k, acc ->
      cond do
        Map.has_key?(map, k) -> Map.put(acc, k, Map.get(map, k))
        Map.has_key?(map, to_string(k)) -> Map.put(acc, k, Map.get(map, to_string(k)))
        true -> acc
      end
    end)
  end

  defp safe_take(_, _), do: %{}

  @spec purge(String.t()) :: :ok
  def purge(agent_id) when is_binary(agent_id) do
    :mnesia.dirty_index_read(@table, agent_id, :agent_id)
    |> Enum.each(fn {@table, key, _aid, _t, _sid, _wid, _ev} = record ->
      :mnesia.dirty_delete(@table, key)
      Index.delete_for(record)
    end)

    :ok
  end

  @doc """
  Delete every event with `ts_usec <= ts_usec`. Walks the ordered_set from the
  oldest key and stops at the first newer one, so the cost is proportional to
  the rows deleted, not the table size. Returns `{:error, reason}` (instead of
  exiting) when Mnesia is unavailable (issue #113).
  """
  @spec purge_older_than(integer()) :: :ok | {:error, term()}
  def purge_older_than(ts_usec) when is_integer(ts_usec) do
    purge_walk(:mnesia.dirty_first(@table), ts_usec)
  catch
    :exit, reason -> {:error, reason}
  end

  defp purge_walk(:"$end_of_table", _cutoff), do: :ok

  defp purge_walk({ts, _id} = key, cutoff) when ts <= cutoff do
    next = :mnesia.dirty_next(@table, key)
    Enum.each(:mnesia.dirty_read(@table, key), &Index.delete_for/1)
    :mnesia.dirty_delete(@table, key)
    purge_walk(next, cutoff)
  end

  defp purge_walk(_newer, _cutoff), do: :ok

  @spec count() :: non_neg_integer()
  def count do
    case :mnesia.table_info(@table, :size) do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  # -- Record ↔ Event --------------------------------------------------------

  defp from_record({@table, _key, _aid, _type, _sid, _wid, event}), do: event

  # Walk one index prefix in `order`, reading each event by key, until `limit` rows
  # satisfy the remaining filters.
  defp indexed_walk(kind, value, filters, order, limit) do
    range = {Map.get(filters, :from_ts), Map.get(filters, :to_ts)}

    {rows, _} =
      Index.reduce(kind, value, order, range, {[], 0}, fn key, {acc, n} ->
        case :mnesia.dirty_read(@table, key) do
          [row] ->
            if row_matches?(row, filters) do
              acc = [row | acc]
              {if(n + 1 >= limit, do: :halt, else: :cont), {acc, n + 1}}
            else
              {:cont, {acc, n}}
            end

          _ ->
            {:cont, {acc, n}}
        end
      end)

    Enum.reverse(rows)
  end

  # -- Row filters / ordering (operate on the record tuple, before decoding) ---

  defp row_matches?({@table, {ts, _id}, aid, type, sid, wid, event}, filters) do
    eq?(filters, :equation_id, Map.get(event.provenance || %{}, :equation_id)) and
      eq?(filters, :agent_id, aid) and eq?(filters, :type, type) and
      eq?(filters, :spec_id, sid) and eq?(filters, :world_run_id, wid) and
      bound?(filters, :from_ts, &(ts >= &1)) and bound?(filters, :to_ts, &(ts <= &1))
  end

  defp eq?(filters, key, actual) do
    case Map.get(filters, key) do
      nil -> true
      v -> actual == v
    end
  end

  defp bound?(filters, key, pred) do
    case Map.get(filters, key) do
      nil -> true
      v -> pred.(v)
    end
  end

  # Push the time bounds and equality filters into the match spec.
  defp select_spec(filters) do
    guards =
      [
        {:from_ts, fn v -> {:>=, :"$1", v} end},
        {:to_ts, fn v -> {:"=<", :"$1", v} end},
        {:type, fn v -> {:"=:=", :"$4", v} end},
        {:spec_id, fn v -> {:"=:=", :"$5", v} end},
        {:world_run_id, fn v -> {:"=:=", :"$6", v} end}
      ]
      |> Enum.flat_map(fn {key, build} ->
        case Map.get(filters, key) do
          nil -> []
          v -> [build.(v)]
        end
      end)

    [{{@table, {:"$1", :"$2"}, :"$3", :"$4", :"$5", :"$6", :_}, guards, [:"$_"]}]
  end

  # Walk the ordered_set key range in `order`, stopping once `limit` rows match
  # or the opposite time bound is passed.
  defp walk(filters, order, limit) do
    first =
      case {order, Map.get(filters, :from_ts), Map.get(filters, :to_ts)} do
        {:asc, nil, _} -> :mnesia.dirty_first(@table)
        {:asc, from, _} -> :mnesia.dirty_next(@table, {from, ""})
        {:desc, _, nil} -> :mnesia.dirty_last(@table)
        # every {to, binary_id} key sorts before {to + 1, ""}
        {:desc, _, to} -> :mnesia.dirty_prev(@table, {to + 1, ""})
      end

    walk(first, filters, order, limit, [], 0)
  end

  defp walk(:"$end_of_table", _filters, _order, _limit, acc, _n), do: Enum.reverse(acc)

  defp walk({ts, _id} = key, filters, order, limit, acc, n) do
    if out_of_range?(ts, filters, order) do
      Enum.reverse(acc)
    else
      {acc, n} =
        case :mnesia.dirty_read(@table, key) do
          [row] -> if row_matches?(row, filters), do: {[row | acc], n + 1}, else: {acc, n}
          _ -> {acc, n}
        end

      if limit != :infinity and n >= limit do
        Enum.reverse(acc)
      else
        next =
          case order do
            :asc -> :mnesia.dirty_next(@table, key)
            :desc -> :mnesia.dirty_prev(@table, key)
          end

        walk(next, filters, order, limit, acc, n)
      end
    end
  end

  defp out_of_range?(ts, filters, :asc), do: not bound?(filters, :to_ts, &(ts <= &1))
  defp out_of_range?(ts, filters, :desc), do: not bound?(filters, :from_ts, &(ts >= &1))

  defp sort_rows(rows, :asc), do: Enum.sort_by(rows, &elem(&1, 1))
  defp sort_rows(rows, :desc), do: Enum.sort_by(rows, &elem(&1, 1), :desc)
end
