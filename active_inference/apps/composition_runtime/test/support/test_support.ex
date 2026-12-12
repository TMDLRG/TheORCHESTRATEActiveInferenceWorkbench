defmodule CompositionRuntime.TestSupport do
  @moduledoc false
  # Shared fixtures for composition regression tests (compiled in :test only).

  alias AgentPlane.{BundleBuilder, JidoInstance, Runtime}

  @doc "A valid single-agent spec (tiny maze bundle, no spec_id so no Mnesia needed)."
  def agent(agent_id) do
    blanket = SharedContracts.Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    %{agent_id: agent_id, role: :single, bundle: bundle, blanket: blanket, goal_idx: 8}
  end

  @doc "Deploy a composition of valid agents."
  def deploy(composition_id, agent_ids, wires \\ []) do
    CompositionRuntime.deploy(%{
      composition_id: composition_id,
      agents: Enum.map(agent_ids, &agent/1),
      wires: wires
    })
  end

  @doc "Build a `Jido.Signal` with a test source."
  def signal(type, data, opts \\ []) do
    Jido.Signal.new!(Map.merge(%{type: type, source: "/test", data: data}, Map.new(opts)))
  end

  @doc "Stop every composition and agent so tests do not leak into each other."
  def clean_slate do
    for %{composition_id: id} <- CompositionRuntime.list() do
      _ = CompositionRuntime.terminate(id)
    end

    for {id, _pid} <- JidoInstance.list_agents(), do: Runtime.stop_agent(id)
    :ok
  end

  @doc "Poll `fun` until truthy (event-driven wait on a restart; no sleeps)."
  def await(fun, tries \\ 400) do
    cond do
      v = fun.() ->
        v

      tries == 0 ->
        raise "condition not reached"

      true ->
        receive do
        after
          5 -> await(fun, tries - 1)
        end
    end
  end
end
