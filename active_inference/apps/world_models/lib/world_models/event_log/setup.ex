defmodule WorldModels.EventLog.Setup do
  @moduledoc """
  Plan §8.5 — boots Mnesia with the schema + `world_models_events` table.

  Safe to call many times; idempotent. Called from
  `WorkbenchWeb.Application.start/2` in dev/prod; tests call it explicitly
  after `WorldModels.MnesiaCase` provides an isolated dir.
  """

  require Logger

  alias WorldModels.EventLog.Index

  @table :world_models_events
  # Record layout: {table, key, agent_id, type, spec_id, world_run_id, event}
  # Primary key = {ts_usec, id} (ordered_set for monotonic scan).
  @attributes [:key, :agent_id, :type, :spec_id, :world_run_id, :event]

  # Plan §12 Phase 5 — Spec persistence + live-agent directory.
  @specs_table :world_models_specs
  # Record layout: {table, id, archetype_id, family_id, hash, spec_struct}
  @specs_attributes [:id, :archetype_id, :family_id, :hash, :spec]

  @live_agents_table :world_models_live_agents
  # Record layout: {table, agent_id, spec_id, pid, started_at_usec}
  # ram_copies only — live-agent mapping is process-bound, not persisted.
  @live_agents_attributes [:agent_id, :spec_id, :pid, :started_at_usec]

  # Studio S2 -- durable agent-lifecycle directory for the /studio subsystem.
  # Record layout: {table, agent_id, spec_id, source, recipe_slug, pid,
  #                 state, name, started_at_usec, updated_at_usec, world_id}
  # disc_copies -- state survives Phoenix restart.  `AgentPlane.Instances`
  # reconciles against live pids on boot and demotes orphaned :live rows
  # to :stopped.  Indexed by state + spec_id for dashboard filters.
  @instances_table :agent_plane_instances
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

  @spec instances_table() :: atom()
  def instances_table, do: @instances_table

  @spec table() :: atom()
  def table, do: @table

  @spec attributes() :: [atom()]
  def attributes, do: @attributes

  @spec specs_table() :: atom()
  def specs_table, do: @specs_table

  @spec live_agents_table() :: atom()
  def live_agents_table, do: @live_agents_table

  @spec ensure_schema!() :: :ok
  def ensure_schema! do
    # Mnesia does not create the parent dir for its schema files; do it
    # ourselves based on the configured :mnesia, :dir env.
    case Application.get_env(:mnesia, :dir) do
      nil ->
        :ok

      dir when is_list(dir) ->
        File.mkdir_p!(List.to_string(dir))

      dir when is_binary(dir) ->
        File.mkdir_p!(dir)
    end

    ensure_disc_schema!()

    create_table!(@table,
      attributes: @attributes,
      disc_copies: [node()],
      type: :ordered_set,
      index: [:agent_id, :type]
    )

    # Specs: disc-durable, indexed by archetype + family + hash so the
    # Builder list view + Glass Engine back-traces are O(1) lookups.
    create_table!(@specs_table,
      attributes: @specs_attributes,
      disc_copies: [node()],
      type: :set,
      index: [:archetype_id, :family_id, :hash]
    )

    # Live agents: ephemeral, RAM-only, indexed by spec_id for
    # `live_for_spec/1`.
    create_table!(@live_agents_table,
      attributes: @live_agents_attributes,
      ram_copies: [node()],
      type: :set,
      index: [:spec_id]
    )

    # Studio S2 -- durable agent-lifecycle instances.
    create_table!(@instances_table,
      attributes: @instances_attributes,
      disc_copies: [node()],
      type: :set,
      index: [:state, :spec_id]
    )

    # Agent/equation secondary index of the event log (issue #336).
    create_table!(Index.table(),
      attributes: Index.attributes(),
      disc_copies: [node()],
      type: :ordered_set
    )

    wait_for_tables!([@table, @specs_table, @live_agents_table, @instances_table, Index.table()])
    Index.backfill()
  end

  @doc """
  Wait for Mnesia tables to finish loading (issue #72).

  A large disc table can take far longer than a fixed 5 s to load cold (a
  650k-row event log needs ~20 s), and a bare `MatchError` on the timeout made
  the whole application boot-loop. This waits in `:timeout_ms` slices and keeps
  retrying (logging each slice) until `:max_wait_ms` is exhausted, then raises a
  descriptive error.

  Options (all optional):

    * `:timeout_ms` - slice length; app env `:world_models, :table_load_timeout_ms`
      (default 30_000)
    * `:max_wait_ms` - total budget; app env `:world_models, :table_load_max_wait_ms`
      (default 600_000)
    * `:waiter` - `(tables, timeout -> :ok | {:timeout, tables} | {:error, term})`,
      defaults to `:mnesia.wait_for_tables/2` (injectable for tests)
  """
  @spec wait_for_tables!([atom()], keyword()) :: :ok
  def wait_for_tables!(tables, opts \\ []) when is_list(tables) do
    timeout = Keyword.get_lazy(opts, :timeout_ms, fn -> env(:table_load_timeout_ms, 30_000) end)

    max_wait =
      Keyword.get_lazy(opts, :max_wait_ms, fn -> env(:table_load_max_wait_ms, 600_000) end)

    waiter = Keyword.get(opts, :waiter, &:mnesia.wait_for_tables/2)
    do_wait(tables, timeout, max_wait, waiter, 0)
  end

  defp do_wait(tables, timeout, max_wait, waiter, waited) do
    case waiter.(tables, timeout) do
      :ok ->
        :ok

      {:timeout, pending} ->
        waited = waited + timeout

        if waited >= max_wait do
          raise "Mnesia tables #{inspect(pending)} did not load within #{waited} ms " <>
                  "(raise :world_models, :table_load_max_wait_ms for very large tables)"
        else
          Logger.warning(
            "Mnesia tables #{inspect(pending)} still loading after #{waited} ms; waiting"
          )

          do_wait(tables, timeout, max_wait, waiter, waited)
        end

      {:error, reason} ->
        raise "Mnesia wait_for_tables failed for #{inspect(tables)}: #{inspect(reason)}"
    end
  end

  defp env(key, default), do: Application.get_env(:world_models, key, default)

  # A disc schema already on disk (every boot after the first) must be left alone:
  # the OTP :mnesia application has usually already started and is loading the tables
  # from disc, and stopping it mid-load made the loader insert into a table that had
  # just been removed (ArgumentError :ets.insert on every boot with data).
  defp ensure_disc_schema! do
    await_startup()

    cond do
      disc_schema_running?() ->
        :ok

      disc_schema_on_disk?() ->
        load_disc_schema!()

      true ->
        create_disc_schema!()
    end
  end

  # Mnesia still coming up: its tables may be loading, so wait instead of judging
  # (and never stop it here).
  defp await_startup(tries \\ 600) do
    if tries > 0 and :mnesia.system_info(:is_running) == :starting do
      receive do
      after
        50 -> await_startup(tries - 1)
      end
    else
      :ok
    end
  end

  # A schema is on disk but Mnesia is not running it: either stopped, or running
  # RAM-only (issue #318: started before the directory was in place). A RAM-only
  # instance has nothing loading from disc, so restarting it is safe -- and it is the
  # only way to make it load the disc schema, keeping the rows stored there.
  defp load_disc_schema! do
    check_schema_file!()
    warn_ram_loss()
    _ = :mnesia.stop()

    case :mnesia.start() do
      :ok -> :ok
      {:error, reason} -> raise "Mnesia could not start on #{schema_path()}: #{inspect(reason)}"
    end

    if disc_schema_running?() do
      :ok
    else
      raise "Mnesia found schema.DAT in #{inspect(Application.get_env(:mnesia, :dir))} but " <>
              "cannot run it as a disc schema on #{inspect(node())}: was it created by " <>
              "another node name?"
    end
  end

  defp disc_schema_running? do
    :mnesia.system_info(:is_running) == :yes and
      :mnesia.table_info(:schema, :storage_type) == :disc_copies
  catch
    _, _ -> false
  end

  defp disc_schema_on_disk? do
    case Application.get_env(:mnesia, :dir) do
      nil -> false
      dir -> File.exists?(Path.join(to_string(dir), "schema.DAT"))
    end
  end

  # No usable disc schema: Mnesia may have been auto-started with a RAM-only schema,
  # where `create_schema/1` is a silent no-op that later rejects `disc_copies` tables
  # with `:bad_type`. Stop it first, then create a disc-backed schema from scratch.
  # Mnesia's answer to an unreadable schema is a fatal crash and a core dump, so
  # check the file (a dets file) first and say what is wrong (#318 follow-up).
  defp check_schema_file! do
    path = schema_path()

    unless :dets.is_dets_file(String.to_charlist(path)) == true do
      raise "#{path} is not a readable Mnesia schema.DAT (empty or corrupt). Restore it " <>
              "from a backup, or move the directory aside to start with an empty log."
    end
  end

  # A RAM-only Mnesia may hold tables of other applications; they die with it.
  defp warn_ram_loss do
    if :mnesia.system_info(:is_running) == :yes do
      tables = :mnesia.system_info(:local_tables) -- [:schema]

      Logger.warning(
        "Restarting a RAM-only Mnesia to load the disc schema; its RAM-only tables are " <>
          "dropped: #{inspect(tables)}"
      )
    end
  end

  defp schema_path,
    do: Path.join(to_string(Application.get_env(:mnesia, :dir)), "schema.DAT")

  defp create_disc_schema!(retries \\ 2) do
    _ = :mnesia.stop()

    case :mnesia.create_schema([node()]) do
      :ok ->
        :ok = :mnesia.start()

      {:error, {_, {:already_exists, _}}} ->
        :ok = :mnesia.start()

      {:error, reason} ->
        cond do
          already_exists?(reason) ->
            :ok = :mnesia.start()

          # Seen once on Windows: "Cannot install fallback, :enoent" when the schema
          # directory vanished between mkdir_p and the install (a racing cleanup).
          retries > 0 and :binary.match(:erlang.term_to_binary(reason), "enoent") != :nomatch ->
            ensure_mnesia_dir!()
            create_disc_schema!(retries - 1)

          true ->
            raise "Mnesia schema create failed: #{inspect(reason)}"
        end
    end
  end

  defp ensure_mnesia_dir! do
    case Application.get_env(:mnesia, :dir) do
      nil -> :ok
      dir -> File.mkdir_p!(to_string(dir))
    end
  end

  defp create_table!(name, opts) do
    case :mnesia.create_table(name, opts) do
      {:atomic, :ok} -> :ok
      {:aborted, {:already_exists, ^name}} -> :ok
      {:aborted, other} -> raise "Mnesia table create failed (#{name}): #{inspect(other)}"
    end
  end

  defp already_exists?(reason) do
    reason
    |> :erlang.term_to_binary()
    |> :binary.match("already_exists")
    |> case do
      :nomatch -> false
      _ -> true
    end
  end

  # Supervision-tree child spec — exits after running ensure_schema!/0 so
  # later children can start knowing Mnesia is up.
  def child_spec(_opts) do
    %{
      id: __MODULE__,
      start: {Task, :start_link, [&__MODULE__.ensure_schema!/0]},
      restart: :transient,
      type: :worker
    }
  end
end
