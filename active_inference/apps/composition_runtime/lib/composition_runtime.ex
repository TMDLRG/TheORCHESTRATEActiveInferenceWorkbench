defmodule CompositionRuntime do
  @moduledoc """
  Lego-uplift Phase E — host multi-agent compositions on pure Jido.

  A composition is N Jido agents + M world engines + one `SignalBroker`
  that routes `Jido.Signal` values between the agents. Agents never talk
  via raw `send/2`; every cross-agent message is a `Jido.Signal` with a
  `:target_agent_id` metadata key that the broker uses to look up the
  destination pid from the live-agent directory.

  The public surface is deliberately thin: `deploy/1` takes a
  composition-spec map and returns `{:ok, composition_id}`. The returned
  id is the primary key in `CompositionRuntime.Registry`.
  """

  alias CompositionRuntime.{Composition, Registry, SignalBroker}

  @type agent_spec :: %{
          required(:agent_id) => String.t(),
          required(:role) => :meta | :sub | :single,
          required(:bundle) => map(),
          required(:blanket) => SharedContracts.Blanket.t(),
          optional(:spec_id) => String.t() | nil
        }

  @type wire :: %{
          required(:from_agent_id) => String.t(),
          required(:to_agent_id) => String.t(),
          required(:signal_type) => String.t(),
          optional(:transform) => (map() -> map())
        }

  @type composition :: %{
          required(:composition_id) => String.t(),
          required(:agents) => [agent_spec()],
          required(:wires) => [wire()]
        }

  @doc """
  Deploy a composition: start its supervisor + broker, boot every agent
  **synchronously**, and only then advertise it in the registry.

  Returns `{:ok, composition_id}` or `{:error, %Jido.Error.*{}}`:

    * malformed input, duplicate agent ids in the composition, or ids already
      owned by a running agent (agent ids share one global Jido namespace) ->
      `ValidationError` (`details.reason` / `details.conflicts` / `details.duplicates`);
    * the composition id is already deployed with a *different* agent set or
      wires -> `ValidationError` with `details.reason == :already_deployed`
      (call `terminate/1` first); redeploying the identical composition is an
      idempotent `{:ok, id}`;
    * an agent fails to boot (malformed bundle raises, Jido refuses the id, ...) ->
      `ExecutionError`. Everything already started is stopped and the
      composition is not registered, so a bad deploy never leaves residue and
      never affects other compositions (issues #31, #171, #32).

  `:wires` is optional (defaults to `[]`).
  """
  @spec deploy(composition() | map()) :: {:ok, String.t()} | {:error, Jido.Error.t()}
  def deploy(%{composition_id: id, agents: agents} = composition)
      when is_binary(id) and id != "" and is_list(agents) do
    wires = Map.get(composition, :wires, [])

    with :ok <- validate(agents, wires),
         :new <- check_existing(id, agents, wires),
         :ok <- check_conflicts(agents),
         {:ok, _sup} <- start_supervisor(id, agents, wires),
         :ok <- boot_agents(id, agents) do
      :ok = Registry.put(id, agents, wires)
      {:ok, id}
    else
      {:ok, ^id} = same -> same
      {:error, _} = err -> err
    end
  end

  def deploy(other) do
    {:error,
     Jido.Error.validation_error(
       "composition must be a map with a binary :composition_id and a list :agents",
       field: :composition,
       details: %{reason: :malformed_composition, got: inspect(other, limit: 5)}
     )}
  end

  @doc """
  Tear a composition down: stop every agent it started, stop its supervisor and
  broker, and remove its registry entry. `{:error, not_found}` if it is not
  deployed.
  """
  @spec terminate(String.t()) :: :ok | {:error, Jido.Error.t()}
  def terminate(id) when is_binary(id) do
    sup = Composition.whereis(id)
    registered = Registry.fetch(id)

    if is_nil(sup) and registered == :error do
      {:error,
       Jido.Error.routing_error("composition #{inspect(id)} is not deployed",
         details: %{reason: :not_found, composition_id: id}
       )}
    else
      # Only agents this composition actually owns: the pid its broker holds must still
      # be the server registered under that id. An id that was freed and reused by
      # someone else is not ours to stop (issue #324).
      {owned, recovering} =
        case sup && SignalBroker.owned(id) do
          %{agents: agents, recovering: ids} -> {agents, ids}
          _ -> {Registry.pids(id), []}
        end

      # Stop the broker first so it cannot route to agents being torn down.
      if sup, do: DynamicSupervisor.terminate_child(CompositionRuntime.RootSupervisor, sup)

      owned
      |> Enum.filter(fn {aid, pid} -> AgentPlane.Runtime.whereis(aid) == pid end)
      |> Enum.map(&elem(&1, 0))
      |> stop_agents()

      # A crashed agent comes back under a new pid, which the broker may not know yet.
      # It is still ours, and stopping it before it is back would stop nothing.
      Enum.each(recovering, &await_running/1)
      stop_agents(recovering)

      Registry.delete(id)
      :ok
    end
  end

  @doc """
  Forward a Jido.Signal to its `:target_agent_id` destination.

  Called from an agent's `on_emit/2` callback or from the broker itself
  when it picks up signals off the shared bus. No raw `send/2`.
  """
  @spec route(String.t(), Jido.Signal.t()) :: :ok | {:error, term()}
  def route(composition_id, signal) do
    SignalBroker.route(composition_id, signal)
  end

  @doc "List deployed compositions."
  @spec list() :: [%{composition_id: String.t(), agents: [agent_spec()], wires: [wire()]}]
  def list, do: Registry.list()

  @doc "Look up a composition by id."
  @spec fetch(String.t()) ::
          {:ok, %{composition_id: String.t(), agents: [agent_spec()], wires: [wire()]}} | :error
  def fetch(id), do: Registry.fetch(id)

  # -- Deploy helpers -------------------------------------------------------

  defp validate(agents, wires) do
    cond do
      not Enum.all?(agents, &valid_agent_id?/1) ->
        invalid(:malformed_agent, "every agent needs a non-empty binary :agent_id")

      not is_list(wires) or not Enum.all?(wires, &is_map/1) ->
        invalid(:malformed_wires, ":wires must be a list of maps")

      (dups = duplicates(Enum.map(agents, & &1.agent_id))) != [] ->
        invalid(:duplicate_agent_ids, "duplicate agent ids in composition", %{duplicates: dups})

      true ->
        :ok
    end
  end

  # "" would be replaced by a generated id that nothing tracks (issue #324).
  defp valid_agent_id?(%{agent_id: id}), do: is_binary(id) and id != ""
  defp valid_agent_id?(_), do: false

  defp duplicates(ids) do
    ids |> Enum.frequencies() |> Enum.filter(fn {_, n} -> n > 1 end) |> Enum.map(&elem(&1, 0))
  end

  # Agent ids share one global Jido namespace; refuse rather than silently
  # target another composition's agent (issue #171). Ids declared by a deployed
  # composition stay reserved even while that agent is down (issue #324).
  defp check_conflicts(agents) do
    reserved =
      MapSet.new(Registry.list(), & &1.composition_id)
      |> Enum.flat_map(fn cid ->
        case Registry.fetch(cid) do
          {:ok, %{agents: a}} -> Enum.map(a, & &1.agent_id)
          :error -> []
        end
      end)
      |> MapSet.new()

    conflicts =
      agents
      |> Enum.map(& &1.agent_id)
      |> Enum.filter(&(MapSet.member?(reserved, &1) or is_pid(AgentPlane.Runtime.whereis(&1))))

    if conflicts == [] do
      :ok
    else
      invalid(:agent_id_in_use, "agent ids already running or reserved", %{conflicts: conflicts})
    end
  end

  # Redeploying the *same* composition is an idempotent no-op when its agents are all
  # up; if some are gone it is rebuilt. A different spec under a live id is an
  # explicit error (it used to return {:ok, id} while silently keeping the old graph
  # -- issues #32, #324).
  defp check_existing(id, agents, wires) do
    case Registry.fetch(id) do
      :error ->
        :new

      {:ok, existing} ->
        cond do
          fingerprint(existing.agents) != fingerprint(agents) or existing.wires != wires ->
            already_deployed(id)

          healthy?(id, existing.agents) ->
            {:ok, id}

          true ->
            _ = terminate(id)
            :new
        end
    end
  end

  # Everything that defines an agent's behaviour; `:bundle_id` is a per-build
  # instance id (#29), so rebuilding the same spec is still "identical".
  defp fingerprint(agents) do
    agents
    |> Enum.map(fn a ->
      bundle =
        case Map.get(a, :bundle) do
          %{} = b -> Map.delete(b, :bundle_id)
          other -> other
        end

      {a.agent_id, Map.get(a, :role), Map.get(a, :goal_idx), Map.get(a, :blanket),
       Map.get(a, :spec_id), bundle}
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp healthy?(id, agents) do
    registered = SignalBroker.agents(id)

    is_map(registered) and
      Enum.all?(agents, fn a ->
        pid = AgentPlane.Runtime.whereis(a.agent_id)
        is_pid(pid) and Map.get(registered, a.agent_id) == pid
      end)
  end

  defp already_deployed(id) do
    invalid(:already_deployed, "composition #{inspect(id)} is already deployed", %{
      composition_id: id
    })
  end

  defp invalid(reason, message, extra \\ %{}) do
    {:error,
     Jido.Error.validation_error(message,
       field: :composition,
       details: Map.put(extra, :reason, reason)
     )}
  end

  defp start_supervisor(id, agents, wires) do
    spec = {Composition, %{composition_id: id, agents: agents, wires: wires}}

    case DynamicSupervisor.start_child(CompositionRuntime.RootSupervisor, spec) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, _}} ->
        already_deployed(id)

      {:error, reason} ->
        {:error,
         Jido.Error.execution_error("composition supervisor failed to start",
           details: %{reason: :supervisor_start_failed, cause: inspect(reason)}
         )}
    end
  end

  # Boot agents one by one in the caller; on the first failure stop what was
  # started, drop the supervisor and report a structured error.
  defp boot_agents(id, agents) do
    result =
      Enum.reduce_while(agents, {:ok, []}, fn agent, {:ok, started} ->
        case start_agent(agent) do
          {:ok, agent_id, pid} ->
            case SignalBroker.register_agent(id, agent_id, pid) do
              :ok -> {:cont, {:ok, [agent_id | started]}}
              {:error, _} = err -> {:halt, {err, [agent_id | started]}}
            end

          {:error, reason} ->
            {:halt, {{:error, boot_error(agent, reason)}, started}}
        end
      end)

    case result do
      {:ok, _started} ->
        :ok

      {{:error, _} = err, started} ->
        stop_agents(started)

        if sup = Composition.whereis(id),
          do: DynamicSupervisor.terminate_child(CompositionRuntime.RootSupervisor, sup)

        err
    end
  end

  # Stop agents and wait until their ids are free again: the Jido registry drops
  # a dead process's name asynchronously, and an immediate re-deploy of the same
  # ids must not trip the conflict check on a stale entry.
  defp stop_agents(agent_ids) do
    Enum.each(agent_ids, &AgentPlane.Runtime.stop_agent/1)
    Enum.each(agent_ids, &await_released/1)
  end

  defp await_running(agent_id, tries \\ 200) do
    if tries > 0 and is_nil(AgentPlane.Runtime.whereis(agent_id)) do
      receive do
      after
        5 -> await_running(agent_id, tries - 1)
      end
    else
      :ok
    end
  end

  defp await_released(agent_id, tries \\ 200) do
    if tries > 0 and is_pid(AgentPlane.Runtime.whereis(agent_id)) do
      receive do
      after
        5 -> await_released(agent_id, tries - 1)
      end
    else
      :ok
    end
  end

  defp start_agent(agent) do
    AgentPlane.Runtime.start_agent(agent)
  rescue
    e -> {:error, e}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  defp boot_error(agent, reason) do
    Jido.Error.execution_error("agent #{inspect(agent[:agent_id])} failed to boot",
      details: %{reason: :agent_boot_failed, agent_id: agent[:agent_id], cause: describe(reason)}
    )
  end

  defp describe(%{__exception__: true} = e), do: Exception.message(e)
  defp describe(other), do: inspect(other, limit: 20)
end
