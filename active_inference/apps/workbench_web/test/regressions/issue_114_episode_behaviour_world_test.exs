defmodule WorkbenchWeb.Regressions.Issue114EpisodeBehaviourWorldTest do
  @moduledoc "#114: a minimal WorldBehaviour module boots, steps and finishes through WorkbenchWeb.Episode."
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.{BundleBuilder, Runtime}
  alias SharedContracts.{ActionPacket, Blanket, ObservationPacket}
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog.Setup

  @moduletag issue: [114]

  defmodule CorridorWorld do
    @moduledoc false
    @behaviour WorldPlane.WorldBehaviour

    def id, do: :corridor_behaviour
    def name, do: "Corridor (behaviour test world)"
    def blanket, do: Blanket.maze_default()
    def dims, do: %{n_obs: AgentPlane.ObsAdapter.n_obs(), n_states: :any}
    def boot(_opts), do: Agent.start(fn -> 0 end)

    defp packet(n) do
      ObservationPacket.new(%{
        t: n,
        channels: %{
          wall_north: :wall,
          wall_south: :wall,
          wall_east: :open,
          wall_west: :wall,
          goal_cue: if(n >= 2, do: :here, else: :east),
          tile: if(n >= 2, do: :goal, else: :empty),
          wall_hit: :clear
        },
        world_run_id: "corridor-behaviour",
        terminal?: n >= 2,
        blanket: Blanket.maze_default()
      })
    end

    def current_observation(pid), do: packet(Agent.get(pid, & &1))

    def step(pid, %ActionPacket{}) do
      n = Agent.get_and_update(pid, fn n -> {n + 1, n + 1} end)
      {:ok, packet(n)}
    end

    def terminal?(pid), do: Agent.get(pid, & &1) >= 2
    def reset(pid), do: Agent.update(pid, fn _ -> 0 end)
    def stop(pid), do: Agent.stop(pid)
  end

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    Application.put_env(:world_plane, :behaviour_worlds, [CorridorWorld])
    on_exit(fn -> Application.delete_env(:world_plane, :behaviour_worlds) end)
    :ok
  end

  test "an agent attaches to a behaviour world, steps it to its terminal state, and the run summarises" do
    blanket = Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 1,
        start_idx: 0,
        goal_idx: 2,
        walls: [],
        blanket: blanket,
        horizon: 1,
        policy_depth: 1,
        action_selection: :argmax,
        spec_id: "spec-i114"
      )

    aid = "agent-i114-#{System.unique_integer([:positive])}"

    {:ok, _, _} =
      Runtime.start_tracked_agent(
        %{agent_id: aid, spec_id: "spec-i114", bundle: bundle, blanket: blanket, goal_idx: 2},
        source: :studio
      )

    on_exit(fn -> Runtime.stop_agent(aid) end)

    assert {:ok, pid, _sid} =
             Episode.attach(agent_id: aid, world_id: :corridor_behaviour, max_steps: 5)

    assert {:ok, _} = Episode.step(pid)
    assert {:done, summary} = Episode.step(pid)

    assert summary.terminal?
    assert summary.world.maze == nil and summary.world.pos == nil
    assert summary.steps == 2

    Episode.stop_attached(pid)
  end
end
