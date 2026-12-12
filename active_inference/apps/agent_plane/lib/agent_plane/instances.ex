defmodule AgentPlane.Instances do
  @moduledoc """
  Mnesia-backed CRUD + lifecycle state machine for Studio-tracked agents.
  S2 of the Studio plan.

  Records live in the `:agent_plane_instances` table created by
  `WorldModels.EventLog.Setup`.  State transitions are authoritative --
  every legal transition writes synchronously.

  On Phoenix boot, call `reconcile_orphans/0` to demote any `:live` rows
  whose pid is no longer alive to `:stopped`.  This handles Phoenix
  restart cleanly (Mnesia is `disc_copies` so rows survive, but BEAM
  processes do not).
  """

  alias AgentPlane.Instance
  alias WorldModels.EventLog.Setup

  @table Setup.instances_table()

  @instances_attributes [
    :agent_id,
    :spec_id,
    :source,
    :recipe_slug,
    :pid,
    :state,
    :name,
    :started_at_usec,
    :updated_at_usec,
    :world_id
  ]

  @doc """
  Ensure the Mnesia table exists.  Idempotent; called lazily by every
  public function in case the Setup supervisor hasn't created the table
  yet (e.g. after a hot-reload introducing the table).
  """
  @spec ensure_table!() :: :ok
  def ensure_table! do
    # Start Mnesia if it isn't already (test env may have stopped it).
    _ = :mnesia.start()

    if table_exists?() do
      # Issue #73: never read/write a table that is still loading from disc.
      :ok = Setup.wait_for_tables!([@table])
      upgrade_table!()
    else
      create_table!()
    end
  end

  defp table_exists?, do: @table in :mnesia.system_info(:tables)

  # Tables written before issue #184 have no `world_id` column; add it in place
  # (nil = unknown) so existing agents are kept.
  defp upgrade_table! do
    if :mnesia.table_info(@table, :attributes) == @instances_attributes do
      :ok
    else
      add_world = fn
        row when tuple_size(row) == 10 -> :erlang.append_element(row, nil)
        row -> row
      end

      case :mnesia.transform_table(@table, add_world, @instances_attributes) do
        {:atomic, :ok} -> :ok
        {:aborted, reason} -> raise "AgentPlane.Instances upgrade failed: #{inspect(reason)}"
      end
    end
  end

  defp create_table! do
    opts = [
      {:attributes, @instances_attributes},
      {storage_for_schema(), [node()]},
      {:type, :set},
      {:index, [:state, :spec_id]}
    ]

    case :mnesia.create_table(@table, opts) do
      {:atomic, :ok} ->
        Setup.wait_for_tables!([@table])

      {:aborted, {:already_exists, @table}} ->
        Setup.wait_for_tables!([@table])

      {:aborted, reason} ->
        raise "AgentPlane.Instances table create failed: #{inspect(reason)}"
    end
  end

  # Issue #73: storage follows the *schema* (the only thing Mnesia actually
  # enforces), not the node name. A disc schema -- which `Setup.ensure_schema!/0`
  # creates even on `nonode@nohost` -- gets durable `disc_copies` rows; a
  # RAM-only schema cannot host disc tables (`bad_type`) so it falls back.
  defp storage_for_schema do
    case :mnesia.table_info(:schema, :storage_type) do
      :disc_copies -> :disc_copies
      _ -> :ram_copies
    end
  end

  # -- Create ---------------------------------------------------------------

  @doc """
  Persist a new instance.  Returns `{:ok, Instance.t()}` or `{:error, reason}`.

  Required keys: `:agent_id`, `:spec_id`.  Optional: `:source`
  (default `:studio`), `:recipe_slug`, `:pid`, `:state`
  (default `:live`), `:name`, `:world_id`.
  """
  @spec create(keyword() | map()) :: {:ok, Instance.t()} | {:error, term()}
  def create(fields) when is_list(fields), do: create(Map.new(fields))

  def create(fields) when is_map(fields) do
    ensure_table!()
    now = now_usec()

    instance = %Instance{
      agent_id: fetch!(fields, :agent_id),
      spec_id: fetch!(fields, :spec_id),
      source: Map.get(fields, :source, :studio),
      recipe_slug: Map.get(fields, :recipe_slug),
      world_id: Map.get(fields, :world_id),
      pid: Map.get(fields, :pid),
      state: Map.get(fields, :state, :live),
      name: Map.get(fields, :name),
      started_at_usec: Map.get(fields, :started_at_usec, now),
      updated_at_usec: now
    }

    case :mnesia.sync_transaction(fn -> :mnesia.write(record_from(instance)) end) do
      {:atomic, :ok} -> {:ok, instance}
      {:aborted, reason} -> {:error, reason}
    end
  end

  # -- Read -----------------------------------------------------------------

  @doc "Fetch an instance by agent_id."
  @spec get(String.t()) :: {:ok, Instance.t()} | :error
  def get(agent_id) when is_binary(agent_id) do
    ensure_table!()

    case :mnesia.dirty_read(@table, agent_id) do
      [record] -> {:ok, record |> instance_from() |> reconcile_pid()}
      _ -> :error
    end
  end

  # Issue #29 item 10: the supervisor restarts a killed AgentServer under a new
  # pid, leaving a `:live` row (and the live directory) on the dead one. Reads
  # re-point such a row at the running agent. `Runtime.whereis/1` is authoritative
  # (#274): a row pid that is merely *alive* (a recycled or foreign process) is not
  # trusted. A row whose agent is simply gone is left to `reconcile_orphans/0` (boot)
  # so reads never change lifecycle state.
  defp reconcile_pid(%Instance{state: :live, pid: pid} = i) do
    case AgentPlane.Runtime.whereis(i.agent_id) do
      ^pid -> i
      new when is_pid(new) -> repoint(i, new)
      nil -> i
    end
  end

  defp reconcile_pid(%Instance{} = i), do: i

  @doc """
  Compare-and-swap re-point (#273): inside one transaction, write `new_pid` ONLY if
  the stored row is still the `:live` row carrying the stale pid of `instance` (as the
  caller read it). If a concurrent Stop/Archive/Trash (or another re-point) got there
  first, that newer row is returned untouched. Returns the row now stored.
  """
  @spec repoint(Instance.t(), pid()) :: Instance.t()
  def repoint(%Instance{agent_id: id, pid: stale_pid} = i, new_pid) do
    result =
      :mnesia.sync_transaction(fn ->
        case :mnesia.read(@table, id, :write) do
          [row] ->
            case instance_from(row) do
              %Instance{state: :live, pid: ^stale_pid} = cur ->
                updated = %Instance{cur | pid: new_pid, updated_at_usec: now_usec()}
                :ok = :mnesia.write(record_from(updated))
                {:repointed, updated}

              %Instance{} = cur ->
                {:unchanged, cur}
            end

          [] ->
            {:unchanged, i}
        end
      end)

    case result do
      {:atomic, {:repointed, saved}} ->
        refresh_live_directory(saved)
        saved

      {:atomic, {:unchanged, cur}} ->
        cur

      {:aborted, _} ->
        i
    end
  end

  defp refresh_live_directory(%Instance{spec_id: spec_id, agent_id: agent_id, pid: pid})
       when is_binary(spec_id) and spec_id != "" do
    WorldModels.AgentRegistry.attach_live(agent_id, spec_id, pid)
    :ok
  catch
    :exit, _ -> :ok
  end

  defp refresh_live_directory(_), do: :ok

  @doc """
  List instances.  Filter options:

    * `:state` -- one of `:live | :stopped | :archived | :trashed`
    * `:states` -- list of states; default `[:live, :stopped, :archived]`
      (i.e. trash is hidden unless explicitly requested)
    * `:spec_id` -- filter by spec
    * `:source` -- filter by source tag
  """
  @spec list(keyword()) :: [Instance.t()]
  def list(opts \\ []) do
    ensure_table!()

    all_records =
      :mnesia.dirty_all_keys(@table)
      |> Enum.flat_map(fn key -> :mnesia.dirty_read(@table, key) end)
      |> Enum.map(&(&1 |> instance_from() |> reconcile_pid()))

    all_records
    |> filter_state(opts)
    |> filter_spec(opts)
    |> filter_source(opts)
    |> Enum.sort_by(&(&1.updated_at_usec || 0), :desc)
  end

  # -- Update ---------------------------------------------------------------

  @doc """
  Transition an instance to a new state.  Writes synchronously and stamps
  `updated_at_usec`.  Returns `{:error, :invalid_transition}` if the state
  move is not legal per `AgentPlane.Instance.valid_transition?/2`.
  """
  @spec transition(String.t(), Instance.state(), keyword()) ::
          {:ok, Instance.t()} | {:error, :not_found | :invalid_transition | term()}
  def transition(agent_id, next_state, opts \\ []) when is_binary(agent_id) do
    ensure_table!()

    # Issue #40: read, validate and write in ONE transaction (write lock), so a
    # concurrent transition/purge can never be overwritten by a stale read.
    result =
      :mnesia.sync_transaction(fn ->
        case :mnesia.read(@table, agent_id, :write) do
          [row] ->
            instance = instance_from(row)

            if Instance.valid_transition?(instance.state, next_state) do
              updated = %Instance{
                instance
                | state: next_state,
                  pid: Keyword.get(opts, :pid, maybe_clear_pid(instance.pid, next_state)),
                  updated_at_usec: now_usec()
              }

              :ok = :mnesia.write(record_from(updated))
              {:ok, updated}
            else
              {:error, :invalid_transition}
            end

          [] ->
            {:error, :not_found}
        end
      end)

    case result do
      {:atomic, reply} -> reply
      {:aborted, reason} -> {:error, reason}
    end
  end

  @doc "Update the user-editable display name of an instance."
  @spec rename(String.t(), String.t()) :: {:ok, Instance.t()} | {:error, :not_found}
  def rename(agent_id, name) when is_binary(agent_id) and is_binary(name),
    do: update(agent_id, &%{&1 | name: name})

  @doc "Update just the pid for a live instance (after restart)."
  @spec set_pid(String.t(), pid() | nil) :: {:ok, Instance.t()} | {:error, :not_found}
  def set_pid(agent_id, pid) when is_binary(agent_id),
    do: update(agent_id, &%{&1 | pid: pid})

  # Read and write in one transaction, like `transition/3`: a rename must not bring
  # back the state that a concurrent archive just changed (issue #29).
  defp update(agent_id, fun) do
    ensure_table!()

    result =
      :mnesia.sync_transaction(fn ->
        case :mnesia.read(@table, agent_id, :write) do
          [row] ->
            updated = row |> instance_from() |> fun.() |> Map.put(:updated_at_usec, now_usec())
            :ok = :mnesia.write(record_from(updated))
            {:ok, updated}

          [] ->
            {:error, :not_found}
        end
      end)

    case result do
      {:atomic, reply} -> reply
      {:aborted, reason} -> {:error, reason}
    end
  end

  # -- Delete ---------------------------------------------------------------

  @doc """
  Permanently remove an instance from Mnesia.  Only callable on `:trashed`
  rows -- other states raise.  Used by `/studio/trash` Empty-trash.
  """
  @spec purge(String.t()) :: :ok | {:error, :not_trashed | :not_found}
  def purge(agent_id) when is_binary(agent_id) do
    ensure_table!()

    # Issue #40: the :trashed check and the delete share one transaction, so a
    # concurrent restore is never undone by a purge.
    result =
      :mnesia.sync_transaction(fn ->
        case :mnesia.read(@table, agent_id, :write) do
          [row] ->
            case instance_from(row) do
              %Instance{state: :trashed} -> :mnesia.delete({@table, agent_id})
              _ -> {:error, :not_trashed}
            end

          [] ->
            {:error, :not_found}
        end
      end)

    case result do
      {:atomic, :ok} -> :ok
      {:atomic, {:error, _} = err} -> err
      {:aborted, reason} -> {:error, reason}
    end
  end

  @doc """
  Permanently delete every `:trashed` instance.  Returns the list of
  deleted agent_ids.  Called by the Empty-trash UI confirm flow.
  """
  @spec empty_trash() :: {:ok, [String.t()]} | {:error, term()}
  def empty_trash, do: empty_trash(Enum.map(list(states: [:trashed]), & &1.agent_id))

  @doc """
  Permanently delete only the given `agent_ids`, and only those that are
  still `:trashed` when the delete runs (the check and the delete share one
  transaction, so a concurrent `restore` is never overwritten).  Returns the
  ids actually deleted.  Used by `/studio/trash` so one browser's "Empty
  trash" cannot touch another's agents (issue #86).
  """
  @spec empty_trash([String.t()]) :: {:ok, [String.t()]} | {:error, term()}
  def empty_trash(agent_ids) when is_list(agent_ids) do
    ensure_table!()

    result =
      :mnesia.sync_transaction(fn ->
        for id <- agent_ids,
            [row] <- [:mnesia.read(@table, id, :write)],
            match?(%Instance{state: :trashed}, instance_from(row)) do
          :ok = :mnesia.delete({@table, id})
          id
        end
      end)

    case result do
      {:atomic, ids} -> {:ok, ids}
      # A failed transaction deleted nothing; say so instead of {:ok, []} (#29).
      {:aborted, reason} -> {:error, reason}
    end
  end

  # -- Boot reconciliation --------------------------------------------------

  @doc """
  On Phoenix boot, any `:live` row that is not the AgentServer registered
  under its agent id is demoted to `:stopped`.  Returns the list of reconciled
  agent_ids.  "Some process has that pid" is not enough (issue #220): pid
  numbers are reused after a restart, so a dead agent could look alive.
  Called from `WorkbenchWeb.Application.start/2` after Mnesia is ready.
  """
  @spec reconcile_orphans() :: {:ok, [String.t()]}
  def reconcile_orphans do
    orphans =
      list(states: [:live])
      |> Enum.reject(fn i ->
        is_pid(i.pid) and Jido.whereis(AgentPlane.JidoInstance, i.agent_id) == i.pid
      end)

    reconciled =
      for %Instance{agent_id: id} <- orphans,
          # A row that changed state since the listing (stopped/trashed concurrently)
          # is skipped; one raced row must not abort the whole sweep (#274).
          match?({:ok, _}, transition(id, :stopped, pid: nil)) do
        id
      end

    {:ok, reconciled}
  end

  # -- Internals ------------------------------------------------------------

  defp record_from(%Instance{} = i) do
    {@table, i.agent_id, i.spec_id, i.source, i.recipe_slug, i.pid, i.state, i.name,
     i.started_at_usec, i.updated_at_usec, i.world_id}
  end

  defp instance_from(
         {@table, agent_id, spec_id, source, recipe_slug, pid, state, name, started_at_usec,
          updated_at_usec, world_id}
       ) do
    %Instance{
      agent_id: agent_id,
      spec_id: spec_id,
      source: source,
      recipe_slug: recipe_slug,
      world_id: world_id,
      pid: pid,
      state: state,
      name: name,
      started_at_usec: started_at_usec,
      updated_at_usec: updated_at_usec
    }
  end

  defp filter_state(list, opts) do
    state = opts[:state]
    states = opts[:states]

    cond do
      is_atom(state) and not is_nil(state) ->
        Enum.filter(list, &(&1.state == state))

      is_list(states) ->
        set = MapSet.new(states)
        Enum.filter(list, &MapSet.member?(set, &1.state))

      true ->
        # Default: hide trash unless explicitly requested.
        Enum.reject(list, &(&1.state == :trashed))
    end
  end

  defp filter_spec(list, opts) do
    case opts[:spec_id] do
      nil -> list
      id -> Enum.filter(list, &(&1.spec_id == id))
    end
  end

  defp filter_source(list, opts) do
    case opts[:source] do
      nil -> list
      s -> Enum.filter(list, &(&1.source == s))
    end
  end

  defp fetch!(fields, key) do
    case Map.fetch(fields, key) do
      {:ok, v} -> v
      :error -> raise ArgumentError, "AgentPlane.Instances.create/1 missing #{inspect(key)}"
    end
  end

  defp maybe_clear_pid(_pid, state) when state in [:stopped, :archived, :trashed], do: nil
  defp maybe_clear_pid(pid, _state), do: pid

  defp now_usec, do: System.system_time(:microsecond)
end
