defmodule CompositionRuntime.Composition do
  @moduledoc """
  Supervisor for a single composition: it owns the composition's
  `SignalBroker`. The agents themselves are started by
  `CompositionRuntime.deploy/1` (synchronously, so a failed boot is reported to
  the caller and rolled back -- issue #31) and are tracked by the broker, which
  monitors them.

  The supervisor is `restart: :temporary` under `CompositionRuntime.RootSupervisor`
  so a crash-looping composition can never take the root (and every other
  composition) down with it. If the broker dies it is restarted and recovers
  its agent registrations (issue #32).
  """

  use Supervisor, restart: :temporary

  alias CompositionRuntime.SignalBroker

  @spec start_link(map()) :: Supervisor.on_start()
  def start_link(%{composition_id: id} = spec) do
    Supervisor.start_link(__MODULE__, spec, name: via(id))
  end

  @impl true
  def init(%{composition_id: id} = spec) do
    children = [
      {SignalBroker,
       composition_id: id,
       wires: Map.get(spec, :wires, []),
       agent_ids: Enum.map(Map.get(spec, :agents, []), & &1.agent_id)}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc "Pid of the composition's supervisor, or nil."
  @spec whereis(String.t()) :: pid() | nil
  def whereis(id) do
    case Elixir.Registry.lookup(CompositionRuntime.NameRegistry, {:composition, id}) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp via(id),
    do: {:via, Elixir.Registry, {CompositionRuntime.NameRegistry, {:composition, id}}}
end
