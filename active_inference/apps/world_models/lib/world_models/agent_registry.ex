defmodule WorldModels.AgentRegistry do
  @moduledoc """
  Plan §10.7 — the hinge between Builder (specs) and Runtime (live agents).

  Specs live in the Mnesia `world_models_specs` table (disc-durable); the
  live-agent directory lives in `world_models_live_agents` (ram-only).

  Glass Engine consumes both:
  - signal → spec_id → `fetch_spec/1` → verbatim composition
  - spec_id → `live_for_spec/1` → every running agent instantiated from it
  """

  alias WorldModels.EventLog.Setup
  alias WorldModels.Spec

  @specs Setup.specs_table()
  @live Setup.live_agents_table()

  # -- Spec persistence -----------------------------------------------------

  @spec register_spec(Spec.t()) :: {:ok, Spec.t()} | {:error, term()}
  def register_spec(%Spec{id: id} = spec) when is_binary(id) do
    spec = ensure_hash(spec)
    record = {@specs, spec.id, spec.archetype_id, spec.family_id, spec.hash, spec}

    case :mnesia.sync_transaction(fn -> :mnesia.write(record) end) do
      {:atomic, :ok} -> {:ok, spec}
      {:aborted, reason} -> {:error, reason}
    end
  end

  @spec fetch_spec(String.t()) :: {:ok, Spec.t()} | :error
  def fetch_spec(id) when is_binary(id) do
    case :mnesia.dirty_read(@specs, id) do
      [{@specs, ^id, _archetype, _family, _hash, %Spec{} = spec}] -> {:ok, spec}
      _ -> :error
    end
  end

  @spec list_specs() :: [Spec.t()]
  def list_specs do
    :mnesia.dirty_select(@specs, [{{@specs, :_, :_, :_, :_, :"$1"}, [], [:"$1"]}])
  end

  @spec delete_spec(String.t()) :: :ok | {:error, {:live_agents, [String.t()]}} | {:error, term()}
  def delete_spec(id) when is_binary(id) do
    # Issue #73: the live-agent check and the delete are ONE transaction that
    # write-locks the spec row, so a concurrent `attach_live/3` (which read-locks
    # the same row) is serialised against it -- a live agent can never be
    # attached to a spec that is being deleted.
    result =
      :mnesia.sync_transaction(fn ->
        _ = :mnesia.read(@specs, id, :write)

        {running, dead} =
          @live
          |> :mnesia.index_read(id, :spec_id)
          |> Enum.split_with(fn {@live, _agent, _spec, pid, _started} -> alive?(pid) end)

        # Rows left by dead processes must not block the delete (issue #325).
        Enum.each(dead, &:mnesia.delete({@live, elem(&1, 1)}))

        case running do
          [] ->
            :mnesia.delete({@specs, id})

          live ->
            :mnesia.abort({:live_agents, Enum.map(live, &elem(&1, 1))})
        end
      end)

    case result do
      {:atomic, :ok} -> :ok
      {:aborted, {:live_agents, _} = reason} -> {:error, reason}
      {:aborted, reason} -> {:error, reason}
    end
  end

  # -- Live-agent directory -------------------------------------------------

  @spec attach_live(String.t(), String.t()) :: :ok | {:error, :unknown_spec}
  def attach_live(agent_id, spec_id), do: attach_live(agent_id, spec_id, self())

  @doc """
  Register a live agent under the pid of the process that actually runs it
  (the `Jido.AgentServer`), not the caller (issue #41).
  """
  @spec attach_live(String.t(), String.t(), pid()) :: :ok | {:error, :unknown_spec}
  def attach_live(agent_id, spec_id, pid)
      when is_binary(agent_id) and is_binary(spec_id) and is_pid(pid) do
    # Issue #73: existence check + write in one transaction holding a read lock
    # on the spec row (see `delete_spec/1`).
    result =
      :mnesia.sync_transaction(fn ->
        case :mnesia.read(@specs, spec_id, :read) do
          [] ->
            :mnesia.abort(:unknown_spec)

          [_spec] ->
            started = System.system_time(:microsecond)
            :mnesia.write({@live, agent_id, spec_id, pid, started})
        end
      end)

    case result do
      {:atomic, :ok} -> :ok
      {:aborted, :unknown_spec} -> {:error, :unknown_spec}
      # Mnesia unavailable: exit like the previous dirty reads did, so callers'
      # existing `catch :exit` degradation (AgentPlane.Runtime) keeps working.
      {:aborted, reason} -> exit({:aborted, reason})
    end
  end

  @doc """
  Drop live-directory rows that no longer describe a running agent (boot
  reconciliation, issue #41). With `resolve` (`agent_id -> pid | nil`, e.g.
  `&AgentPlane.Runtime.whereis/1`) a row is kept only if it holds exactly that pid:
  "some local process has this pid" is not enough (issue #325). Without it, rows
  whose pid is dead are dropped. Returns the agent ids removed.
  """
  @spec reconcile_live((String.t() -> pid() | nil) | nil) :: [String.t()]
  def reconcile_live(resolve \\ nil) do
    for {@live, agent_id, _spec, pid, _started} <-
          :mnesia.dirty_match_object({@live, :_, :_, :_, :_}),
        stale?(resolve, agent_id, pid) do
      :mnesia.dirty_delete(@live, agent_id)
      agent_id
    end
  end

  defp stale?(nil, _agent_id, pid), do: not alive?(pid)
  defp stale?(resolve, agent_id, pid), do: resolve.(agent_id) != pid

  defp alive?(pid), do: is_pid(pid) and node(pid) == node() and Process.alive?(pid)

  @spec detach_live(String.t()) :: :ok
  def detach_live(agent_id) when is_binary(agent_id) do
    :mnesia.dirty_delete(@live, agent_id)
    :ok
  end

  @spec live_for_spec(String.t()) :: [String.t()]
  def live_for_spec(spec_id) when is_binary(spec_id) do
    :mnesia.dirty_index_read(@live, spec_id, :spec_id)
    |> Enum.map(fn {@live, agent_id, _spec_id, _pid, _started} -> agent_id end)
  end

  @spec list_live_agents() :: [{String.t(), String.t()}]
  def list_live_agents do
    :mnesia.dirty_select(@live, [
      {{@live, :"$1", :"$2", :_, :_}, [], [{{:"$1", :"$2"}}]}
    ])
  end

  @spec fetch_live(String.t()) ::
          {:ok,
           %{agent_id: String.t(), spec_id: String.t(), pid: pid(), started_at_usec: integer()}}
          | :error
  def fetch_live(agent_id) when is_binary(agent_id) do
    case :mnesia.dirty_read(@live, agent_id) do
      [{@live, ^agent_id, spec_id, pid, started}] ->
        {:ok, %{agent_id: agent_id, spec_id: spec_id, pid: pid, started_at_usec: started}}

      _ ->
        :error
    end
  end

  # -- Helpers --------------------------------------------------------------

  # Never trust a hash carried by the struct: recompute it from the content (#29).
  defp ensure_hash(%Spec{} = s), do: %{s | hash: Spec.provenance_hash(s)}
end
