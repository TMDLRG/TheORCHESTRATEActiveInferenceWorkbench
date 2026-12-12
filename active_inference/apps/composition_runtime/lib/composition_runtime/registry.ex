defmodule CompositionRuntime.Registry do
  @moduledoc """
  In-memory directory of deployed compositions.

  Kept as a plain GenServer (not Elixir's built-in Registry) so we can
  store the list of agents + wires per composition for introspection
  from the Glass Engine and the Builder.

  It also owns a small public ETS table of `{composition_id, agent_id} => pid`
  that each composition's `SignalBroker` writes to, so a restarted broker can
  recover exactly the agents *its* composition started (issue #32).
  """

  use GenServer

  @pids :composition_runtime_agent_pids

  @spec start_link(any()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  @spec put(String.t(), [map()], [map()]) :: :ok
  def put(id, agents, wires), do: GenServer.call(__MODULE__, {:put, id, agents, wires})

  @spec delete(String.t()) :: :ok
  def delete(id) do
    :ets.match_delete(@pids, {{id, :_}, :_})
    GenServer.call(__MODULE__, {:delete, id})
  end

  @spec fetch(String.t()) ::
          {:ok, %{composition_id: String.t(), agents: [map()], wires: [map()]}} | :error
  def fetch(id), do: GenServer.call(__MODULE__, {:fetch, id})

  @spec list() :: [%{composition_id: String.t(), agents: [map()], wires: [map()]}]
  def list, do: GenServer.call(__MODULE__, :list)

  @doc "Record the pid a composition's broker holds for an agent."
  @spec put_pid(String.t(), String.t(), pid()) :: :ok
  def put_pid(composition_id, agent_id, pid) do
    :ets.insert(@pids, {{composition_id, agent_id}, pid})
    :ok
  end

  @doc "Forget an agent's recorded pid."
  @spec delete_pid(String.t(), String.t()) :: :ok
  def delete_pid(composition_id, agent_id) do
    :ets.delete(@pids, {composition_id, agent_id})
    :ok
  end

  @doc "Recorded `%{agent_id => pid}` for a composition (only live pids)."
  @spec pids(String.t()) :: %{String.t() => pid()}
  def pids(composition_id) do
    for {{^composition_id, agent_id}, pid} <- :ets.tab2list(@pids),
        Process.alive?(pid),
        into: %{},
        do: {agent_id, pid}
  end

  # -- GenServer ------------------------------------------------------------

  @impl true
  def init(state) do
    :ets.new(@pids, [:named_table, :public, :set, read_concurrency: true])
    {:ok, state}
  end

  @impl true
  def handle_call({:put, id, agents, wires}, _from, state) do
    entry = %{composition_id: id, agents: agents, wires: wires}
    {:reply, :ok, Map.put(state, id, entry)}
  end

  def handle_call({:delete, id}, _from, state), do: {:reply, :ok, Map.delete(state, id)}

  def handle_call({:fetch, id}, _from, state) do
    case Map.fetch(state, id) do
      {:ok, entry} -> {:reply, {:ok, entry}, state}
      :error -> {:reply, :error, state}
    end
  end

  def handle_call(:list, _from, state), do: {:reply, Map.values(state), state}
end
