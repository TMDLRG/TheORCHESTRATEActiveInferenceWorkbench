defmodule CompositionRuntime.SignalBroker do
  @moduledoc """
  Routes `Jido.Signal` values between the agents that make up a single
  composition.

  **No raw `send/2`**, **no `GenServer.call` to an agent pid**. Delivery
  is always `Jido.AgentServer.cast/2`.

  ## Addressing (issues #32, #172)

  `route/2` resolves the destination in this order:

    1. an explicit `target_agent_id` in the signal `data` (authoritative);
    2. the composition's declared **wires**: every wire whose `signal_type`
       equals `signal.type` and whose `from_agent_id` matches the signal
       `source` (`"/agent/<id>"`, or the bare id) -- the wire's optional
       `transform` is applied to the delivered data;
    3. the legacy descriptive `subject` as an agent id.

  ## Robustness

    * Registered pids are monitored; a `:DOWN` unregisters the agent and a
      route to a dead pid is an error, never `:ok`.
    * Registrations are mirrored in `CompositionRuntime.Registry`'s pid table, so
      a restarted broker recovers its agents.
    * Malformed signals/targets and unknown compositions return
      `{:error, %Jido.Error.*{}}`; the broker never crashes on bad input.
  """

  use GenServer

  alias CompositionRuntime.Registry

  @type state :: %{
          composition_id: String.t(),
          agents: %{String.t() => pid()},
          monitors: %{reference() => String.t()},
          recovering: MapSet.t(String.t()),
          wires: [map()]
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    id = Keyword.fetch!(opts, :composition_id)
    GenServer.start_link(__MODULE__, opts, name: name(id))
  end

  @spec register_agent(String.t(), String.t(), pid()) :: :ok | {:error, Jido.Error.t()}
  def register_agent(composition_id, agent_id, pid) when is_binary(agent_id) and is_pid(pid) do
    call(composition_id, {:register_agent, agent_id, pid})
  end

  @spec unregister_agent(String.t(), String.t()) :: :ok | {:error, Jido.Error.t()}
  def unregister_agent(composition_id, agent_id) do
    call(composition_id, {:unregister_agent, agent_id})
  end

  @spec route(String.t(), Jido.Signal.t()) :: :ok | {:error, Jido.Error.t()}
  def route(composition_id, %Jido.Signal{} = signal), do: call(composition_id, {:route, signal})

  def route(_composition_id, other) do
    {:error,
     Jido.Error.validation_error("route/2 expects a %Jido.Signal{}",
       field: :signal,
       details: %{reason: :not_a_signal, got: inspect(other, limit: 5)}
     )}
  end

  @spec agents(String.t()) :: %{String.t() => pid()} | {:error, Jido.Error.t()}
  def agents(composition_id), do: call(composition_id, :agents)

  @doc """
  What `CompositionRuntime.terminate/1` has to stop: the registered agents, and the ids
  of crashed ones whose restarted process is not registered yet.
  """
  @spec owned(String.t()) ::
          %{agents: %{String.t() => pid()}, recovering: [String.t()]} | {:error, Jido.Error.t()}
  def owned(composition_id), do: call(composition_id, :owned)

  # -- GenServer ------------------------------------------------------------

  @impl true
  def init(opts) do
    state = %{
      composition_id: Keyword.fetch!(opts, :composition_id),
      declared: MapSet.new(Keyword.get(opts, :agent_ids, [])),
      agents: %{},
      monitors: %{},
      recovering: MapSet.new(),
      wires: Keyword.get(opts, :wires, [])
    }

    {:ok, state, {:continue, :recover}}
  end

  # After a crash-restart, re-adopt the live agents this composition started.
  @impl true
  def handle_continue(:recover, state) do
    state =
      state.composition_id
      |> Registry.pids()
      |> Enum.reduce(state, fn {agent_id, pid}, acc -> put_agent(acc, agent_id, pid) end)

    {:noreply, state}
  end

  @impl true
  def handle_call({:register_agent, agent_id, pid}, _from, state) do
    {:reply, :ok, put_agent(state, agent_id, pid)}
  end

  def handle_call({:unregister_agent, agent_id}, _from, state) do
    {:reply, :ok, drop_agent(state, agent_id)}
  end

  def handle_call({:route, signal}, _from, state) do
    reply =
      try do
        do_route(signal, state)
      rescue
        e ->
          {:error,
           Jido.Error.routing_error("could not route signal",
             details: %{reason: :route_failed, exception: Exception.message(e)}
           )}
      end

    {:reply, reply, state}
  end

  def handle_call(:agents, _from, state), do: {:reply, state.agents, state}

  def handle_call(:owned, _from, state) do
    state = Enum.reduce(state.monitors, state, &note_death/2)
    {:reply, %{agents: state.agents, recovering: MapSet.to_list(state.recovering)}, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, reason}, state),
    do: {:noreply, agent_down(state, ref, pid, reason)}

  def handle_info({:recover_agent, agent_id, old_pid, attempt}, state) do
    cond do
      Map.has_key?(state.agents, agent_id) ->
        {:noreply, state}

      (new = AgentPlane.Runtime.whereis(agent_id)) && new != old_pid ->
        {:noreply, put_agent(state, agent_id, new)}

      attempt < 20 ->
        schedule_recovery(agent_id, old_pid, attempt + 1)
        {:noreply, state}

      true ->
        {:noreply, %{state | recovering: MapSet.delete(state.recovering, agent_id)}}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp agent_down(state, ref, pid, reason) do
    case Map.pop(state.monitors, ref) do
      {nil, _} ->
        state

      {agent_id, monitors} ->
        Registry.delete_pid(state.composition_id, agent_id)
        state = %{state | monitors: monitors, agents: Map.delete(state.agents, agent_id)}

        # A crash (not a deliberate stop) of a declared agent: its supervisor restarts
        # it under a new pid, so look for that pid and re-register it (issue #325).
        if crashed?(reason) and MapSet.member?(state.declared, agent_id) do
          schedule_recovery(agent_id, pid, 0)
          %{state | recovering: MapSet.put(state.recovering, agent_id)}
        else
          state
        end
    end
  end

  # A dead agent's `:DOWN` can still be on its way when someone asks what we own.
  defp note_death({ref, agent_id}, state) do
    pid = Map.get(state.agents, agent_id)

    if is_pid(pid) and not Process.alive?(pid) do
      receive do
        {:DOWN, ^ref, :process, ^pid, reason} -> agent_down(state, ref, pid, reason)
      after
        1_000 -> state
      end
    else
      state
    end
  end

  defp crashed?(reason) when reason in [:normal, :shutdown], do: false
  defp crashed?({:shutdown, _}), do: false
  defp crashed?(_), do: true

  defp schedule_recovery(agent_id, old_pid, attempt) do
    delay = min(10 * (attempt + 1), 250)
    Process.send_after(self(), {:recover_agent, agent_id, old_pid, attempt}, delay)
  end

  # -- Registration ---------------------------------------------------------

  defp put_agent(state, agent_id, pid) do
    state = drop_agent(state, agent_id)
    ref = Process.monitor(pid)
    Registry.put_pid(state.composition_id, agent_id, pid)

    %{
      state
      | agents: Map.put(state.agents, agent_id, pid),
        recovering: MapSet.delete(state.recovering, agent_id),
        monitors: Map.put(state.monitors, ref, agent_id)
    }
  end

  defp drop_agent(state, agent_id) do
    {refs, monitors} =
      Enum.split_with(state.monitors, fn {_ref, id} -> id == agent_id end)

    Enum.each(refs, fn {ref, _} -> Process.demonitor(ref, [:flush]) end)
    Registry.delete_pid(state.composition_id, agent_id)

    %{
      state
      | monitors: Map.new(monitors),
        agents: Map.delete(state.agents, agent_id),
        recovering: MapSet.delete(state.recovering, agent_id)
    }
  end

  # -- Routing --------------------------------------------------------------

  defp do_route(%Jido.Signal{} = signal, state) do
    case resolve(signal, state.wires) do
      {:direct, target} ->
        deliver(state, target, signal)

      {:wired, deliveries} ->
        deliveries
        |> Enum.map(fn {target, sig} -> deliver(state, target, sig) end)
        |> Enum.find(:ok, &(&1 != :ok))

      :none ->
        {:error,
         Jido.Error.routing_error("signal has no target and matches no wire",
           details: %{reason: :no_target, type: signal.type, source: signal.source}
         )}

      {:invalid, why} ->
        {:error,
         Jido.Error.routing_error("invalid signal target",
           details: %{reason: :invalid_target, why: why}
         )}
    end
  end

  defp resolve(%Jido.Signal{} = signal, wires) do
    case data_target(signal.data) do
      {:ok, target} ->
        {:direct, target}

      {:invalid, why} ->
        {:invalid, why}

      :none ->
        case matching_wires(signal, wires) do
          [] -> subject_target(signal)
          matched -> {:wired, Enum.map(matched, &wire_delivery(&1, signal))}
        end
    end
  end

  defp data_target(data) when is_map(data) do
    # `Map.get/2` (not Access) so struct payloads do not raise.
    case first_present(Map.get(data, :target_agent_id), Map.get(data, "target_agent_id")) do
      nil -> :none
      id when is_binary(id) and id != "" -> {:ok, id}
      other -> {:invalid, {:target_agent_id, inspect(other, limit: 5)}}
    end
  end

  defp data_target(_), do: :none

  defp first_present(nil, b), do: b
  defp first_present(a, _), do: a

  defp subject_target(%Jido.Signal{subject: s}) when is_binary(s) and s != "", do: {:direct, s}
  defp subject_target(_), do: :none

  defp matching_wires(%Jido.Signal{} = signal, wires) do
    Enum.filter(wires, fn
      %{signal_type: type} = wire when type == signal.type ->
        from_matches?(Map.get(wire, :from_agent_id), signal.source)

      _ ->
        false
    end)
  end

  defp from_matches?(nil, _source), do: true

  defp from_matches?(from, source) when is_binary(from) and is_binary(source) do
    source == from or String.ends_with?(source, "/" <> from)
  end

  defp from_matches?(_, _), do: false

  defp wire_delivery(%{to_agent_id: to} = wire, %Jido.Signal{} = signal) do
    case Map.get(wire, :transform) do
      fun when is_function(fun, 1) and is_map(signal.data) ->
        {to, %{signal | data: fun.(signal.data)}}

      _ ->
        {to, signal}
    end
  end

  defp deliver(state, target, %Jido.Signal{} = signal) do
    case Map.get(state.agents, target) do
      nil ->
        {:error,
         Jido.Error.routing_error("unknown agent #{inspect(target)}",
           target: target,
           details: %{reason: :unknown_agent, agent_id: target}
         )}

      pid ->
        if Process.alive?(pid) do
          dispatch(pid, signal, target)
        else
          {:error,
           Jido.Error.routing_error("agent #{inspect(target)} is not running",
             target: target,
             details: %{reason: :agent_down, agent_id: target}
           )}
        end
    end
  end

  # Deliver via Jido's own cast API so the receiving agent's signal_routes/1
  # pipeline owns the message. No raw send/2.
  defp dispatch(pid, signal, target) do
    case Jido.AgentServer.cast(pid, signal) do
      :ok ->
        :ok

      other ->
        {:error,
         Jido.Error.routing_error("delivery to #{inspect(target)} failed",
           target: target,
           details: %{reason: :delivery_failed, result: inspect(other)}
         )}
    end
  end

  # -- Client plumbing ------------------------------------------------------

  defp name(id), do: {:via, Elixir.Registry, {CompositionRuntime.NameRegistry, {:broker, id}}}

  defp call(composition_id, msg) do
    GenServer.call(name(composition_id), msg)
  catch
    :exit, {:noproc, _} ->
      {:error,
       Jido.Error.routing_error("composition #{inspect(composition_id)} is not deployed",
         details: %{reason: :not_found, composition_id: composition_id}
       )}

    :exit, reason ->
      {:error,
       Jido.Error.routing_error("composition broker unavailable",
         details: %{reason: :broker_unavailable, composition_id: composition_id, exit: reason}
       )}
  end
end
