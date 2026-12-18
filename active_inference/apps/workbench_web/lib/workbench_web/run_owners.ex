defmodule WorkbenchWeb.RunOwners do
  @moduledoc """
  Maps Studio/Labs resources to the browser `owner_id` that created them
  (issues #43, #86, #87, #92, #145).

  Two kinds of resource are owned:

    * **runs** -- an Episode `session_id`; only the owner may mount
      `/studio/run/:id`, drive it, or see it in the "Running" chip.
    * **agents** -- a tracked `agent_id` (an `AgentPlane.Instance`); only the
      owner may see it in `/studio`, open its lifecycle panel, attach a new run
      to it, or stop / archive / trash / restore / delete it. The agents a Labs,
      World or Meadow run starts (never an Instance) are claimed too, so that
      Glass (`/glass`, `/glass/agent/:id`, `/glass/signal/:id`) shows each
      browser only its own agents and their traces.

  Anything with no recorded owner is owned by nobody (deny by default).

  ## Storage

  Claims are held in a public ETS table (fast reads for the nav chip) and
  written through to a Mnesia table (`:workbench_owners`) so they survive a
  restart of this process or of the node. If Mnesia is unavailable the ETS
  copy still works for the life of the node; a missing ETS table is treated as
  "not the owner" instead of raising.

  Stale claims (runs whose Episode is gone; agents with no Instance row, no live
  row and no events left in the log) are removed by a periodic sweep, not on
  every `claim/2`.
  """
  use GenServer

  @table __MODULE__
  @mnesia_table :workbench_owners
  @registry WorkbenchWeb.Episode.Registry
  @sweep_ms :timer.minutes(10)
  # How long an ownerless-looking claim is kept after its resource vanished,
  # so a finished run page can still be revisited by its owner.
  @grace_us :timer.hours(24) * 1000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  # -- Runs -------------------------------------------------------------------

  @doc "Record `owner_id` as the owner of run `session_id`."
  @spec claim(String.t(), String.t() | nil) :: :ok
  def claim(session_id, owner_id), do: put({:run, session_id}, owner_id)

  @doc "True only when `owner_id` is the recorded owner of run `session_id`."
  @spec owner?(String.t(), String.t() | nil) :: boolean()
  def owner?(session_id, owner_id), do: owned?({:run, session_id}, owner_id)

  @doc "Drop the claim on run `session_id` (the run was stopped or deleted)."
  @spec release(String.t()) :: :ok
  def release(session_id), do: drop({:run, session_id})

  @doc "Session ids of the runs owned by `owner_id`."
  @spec session_ids_for(String.t() | nil) :: [String.t()]
  def session_ids_for(owner_id), do: ids_for(:run, owner_id)

  # -- Agents -----------------------------------------------------------------

  @doc """
  Record `owner_id` as the owner of agent `agent_id`: a tracked agent, or one a
  Labs / World / Meadow run started.
  """
  @spec claim_agent(String.t(), String.t() | nil) :: :ok
  def claim_agent(agent_id, owner_id), do: put({:agent, agent_id}, owner_id)

  @doc "True only when `owner_id` is the recorded owner of agent `agent_id`."
  @spec agent_owner?(String.t() | nil, String.t() | nil) :: boolean()
  def agent_owner?(agent_id, owner_id), do: owned?({:agent, agent_id}, owner_id)

  @doc "Drop the claim on agent `agent_id` (the agent was permanently deleted)."
  @spec release_agent(String.t()) :: :ok
  def release_agent(agent_id), do: drop({:agent, agent_id})

  @doc "Agent ids owned by `owner_id`."
  @spec agent_ids_for(String.t() | nil) :: [String.t()]
  def agent_ids_for(owner_id), do: ids_for(:agent, owner_id)

  # -- Specs ------------------------------------------------------------------

  @doc "Record `owner_id` as the author of spec `spec_id` (issue #71)."
  @spec claim_spec(String.t(), String.t() | nil) :: :ok
  def claim_spec(spec_id, owner_id), do: put({:spec, spec_id}, owner_id)

  @doc "True only when `owner_id` saved spec `spec_id`, i.e. may overwrite it."
  @spec spec_owner?(String.t() | nil, String.t() | nil) :: boolean()
  def spec_owner?(spec_id, owner_id), do: owned?({:spec, spec_id}, owner_id)

  # -- Core -------------------------------------------------------------------

  defp put({kind, id} = key, owner_id)
       when kind in [:run, :agent, :spec] and is_binary(id) and is_binary(owner_id) do
    at = System.system_time(:microsecond)

    try do
      :ets.insert(@table, {key, owner_id, at})
    rescue
      ArgumentError -> :ok
    end

    mnesia_write(key, owner_id, at)
    :ok
  end

  defp put(_key, _owner_id), do: :ok

  defp owned?({_kind, id} = key, owner_id) when is_binary(id) and is_binary(owner_id) do
    lookup(key) == owner_id
  end

  defp owned?(_key, _owner_id), do: false

  defp lookup(key) do
    case ets_lookup(key) do
      {:ok, owner} ->
        owner

      :miss ->
        case mnesia_read(key) do
          {owner, at} ->
            _ = ets_insert(key, owner, at)
            owner

          nil ->
            nil
        end
    end
  end

  defp ets_lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, owner, _at}] -> {:ok, owner}
      _ -> :miss
    end
  rescue
    ArgumentError -> :miss
  end

  defp ets_insert(key, owner, at) do
    :ets.insert(@table, {key, owner, at})
  rescue
    ArgumentError -> false
  end

  defp drop({_kind, id} = key) when is_binary(id) do
    try do
      :ets.delete(@table, key)
    rescue
      ArgumentError -> :ok
    end

    mnesia_delete(key)
    :ok
  end

  defp drop(_key), do: :ok

  # The cache may not hold everything: after a restart the durable table can
  # still be loading (issue #220), so the owner index is always consulted too.
  defp ids_for(kind, owner_id) when is_binary(owner_id) do
    Enum.uniq(cached_ids(kind, owner_id) ++ durable_ids(kind, owner_id))
  end

  defp ids_for(_kind, _owner_id), do: []

  defp cached_ids(kind, owner_id) do
    :ets.select(@table, [{{{kind, :"$1"}, owner_id, :_}, [], [:"$1"]}])
  rescue
    ArgumentError -> []
  end

  defp durable_ids(kind, owner_id) do
    for {@mnesia_table, {^kind, id}, _owner, _at} <-
          :mnesia.dirty_index_read(@mnesia_table, owner_id, :owner_id),
        do: id
  catch
    _, _ -> []
  end

  # -- Mnesia write-through ----------------------------------------------------

  defp ensure_mnesia_table do
    case :mnesia.create_table(@mnesia_table, [
           {:attributes, [:key, :owner_id, :at]},
           {storage(), [node()]},
           {:type, :set},
           {:index, [:owner_id]}
         ]) do
      {:atomic, :ok} ->
        loaded()

      {:aborted, {:already_exists, @mnesia_table}} ->
        loaded()

      {:aborted, _} ->
        :error
    end
  catch
    _, _ -> :error
  end

  defp loaded do
    with :ok <- :mnesia.wait_for_tables([@mnesia_table], 5_000) do
      # A table created RAM-only by an earlier version becomes durable.
      if storage() == :disc_copies and
           :mnesia.table_info(@mnesia_table, :storage_type) == :ram_copies,
         do: :mnesia.change_table_copy_type(@mnesia_table, node(), :disc_copies)

      :ok
    else
      _ -> :error
    end
  end

  # Durable whenever the Mnesia schema is, also on an unnamed node (`mix
  # phx.server` runs as `nonode@nohost`). Claims used to be RAM-only there, so a
  # restart orphaned every agent of every browser (issue #92).
  defp storage do
    case :mnesia.table_info(:schema, :storage_type) do
      :disc_copies -> :disc_copies
      _ -> :ram_copies
    end
  end

  defp mnesia_write({kind, id}, owner_id, at) do
    with :ok <- ensure_mnesia_table() do
      :mnesia.dirty_write({@mnesia_table, {kind, id}, owner_id, at})
    end

    :ok
  catch
    _, _ -> :ok
  end

  defp mnesia_read(key) do
    case :mnesia.dirty_read(@mnesia_table, key) do
      [{@mnesia_table, ^key, owner, at}] -> {owner, at}
      _ -> nil
    end
  catch
    _, _ -> nil
  end

  defp mnesia_delete(key) do
    :mnesia.dirty_delete(@mnesia_table, key)
    :ok
  catch
    _, _ -> :ok
  end

  defp mnesia_all do
    for k <- :mnesia.dirty_all_keys(@mnesia_table),
        [{@mnesia_table, ^k, owner, at}] <- [:mnesia.dirty_read(@mnesia_table, k)],
        do: {k, owner, at}
  catch
    _, _ -> []
  end

  # -- GenServer ---------------------------------------------------------------

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    WorkbenchWeb.PathPrefs.init_table()

    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{}, {:continue, :warm}}
  end

  # Warm the cache from the durable copy (a restart must not lock owners out).
  # A large table can take a while to load; keep trying without blocking boot.
  @impl true
  def handle_continue(:warm, state) do
    if ensure_mnesia_table() == :ok,
      do: for({key, owner, at} <- mnesia_all(), do: :ets.insert_new(@table, {key, owner, at})),
      else: Process.send_after(self(), :warm, 5_000)

    {:noreply, state}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep()
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  end

  def handle_info(:warm, state), do: handle_continue(:warm, state)
  def handle_info(_other, state), do: {:noreply, state}

  @doc """
  Remove claims whose run/agent no longer exists and is older than the grace
  period. Runs periodically; exposed for tests.
  """
  @spec sweep() :: :ok
  def sweep do
    cutoff = System.system_time(:microsecond) - @grace_us

    for {{kind, id} = key, _owner, at} <- :ets.tab2list(@table), at < cutoff, gone?(kind, id) do
      drop(key)
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp gone?(:run, id), do: Registry.lookup(@registry, id) == []

  defp gone?(:agent, id), do: AgentPlane.Instances.get(id) == :error and not traced?(id)
  defp gone?(:spec, id), do: WorldModels.AgentRegistry.fetch_spec(id) == :error

  # A Labs / World / Meadow agent never has an Instance row; its owner keeps the
  # claim (and so its Glass trace) while it is live or the log still holds its
  # events. When either cannot be read the claim is kept: it only grants its owner.
  defp traced?(agent_id) do
    WorldModels.AgentRegistry.fetch_live(agent_id) != :error or
      WorldModels.EventLog.query(agent_id: agent_id, limit: 1) != []
  catch
    _, _ -> true
  end
end
