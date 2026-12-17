defmodule WorkbenchWeb.Regressions.Issue107FailedTickMovesNoWorldTest do
  @moduledoc """
  #107 in the episode runners: after a failed Perceive they applied the action of an
  earlier tick to the world. The failure is provoked through the bundle's observation
  adapter, which refuses observations while the switch is on.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorkbenchWeb.Episode.{BirdsongEpisode, MeadowEpisode}
  alias WorldPlane.Worlds
  alias WorldPlane.Worlds.{BirdMeadow, BirdsongCallResponse}

  @moduletag issue: 107
  @moduletag :capture_log

  # The adapter each bundle normally uses, except that it refuses while the switch is on.
  defmodule Switch do
    @moduledoc false
    def set(on?), do: :persistent_term.put(__MODULE__, on?)

    def read(adapter, obs) do
      if :persistent_term.get(__MODULE__, false), do: raise("unreadable observation")
      adapter.to_obs_vector(obs)
    end
  end

  defmodule Maze do
    @moduledoc false
    def n_obs, do: AgentPlane.ObsAdapter.n_obs()
    def to_obs_vector(obs), do: Switch.read(AgentPlane.ObsAdapter, obs)
  end

  defmodule Birdsong do
    @moduledoc false
    def n_obs, do: AgentPlane.BirdsongObsAdapter.n_obs()
    def to_obs_vector(obs), do: Switch.read(AgentPlane.BirdsongObsAdapter, obs)
  end

  defmodule Meadow do
    @moduledoc false
    def n_obs, do: AgentPlane.MeadowObsAdapter.n_obs()
    def to_obs_vector(obs), do: Switch.read(AgentPlane.MeadowObsAdapter, obs)
  end

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    on_exit(fn -> Switch.set(false) end)
    :ok
  end

  defp maze_bundle(world) do
    BundleBuilder.for_maze(
      width: world.width,
      height: world.height,
      start_idx: elem(world.start, 1) * world.width + elem(world.start, 0),
      goal_idx: elem(world.goal, 1) * world.width + elem(world.goal, 0),
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1
    )
  end

  defp with_adapter(bundle, adapter), do: Map.put(bundle, :obs_adapter, adapter)

  for mode <- [:pure, :supervised] do
    test "maze episode (#{mode}): the world stays, and the next good step goes on" do
      world = Worlds.tiny_open_goal()

      {:ok, pid} =
        Episode.start_link(
          session_id: "s-107-#{unquote(mode)}",
          maze: world,
          blanket: Blanket.maze_default(),
          bundle: with_adapter(maze_bundle(world), Maze),
          agent_id: "agent-107-#{unquote(mode)}",
          max_steps: 5,
          goal_idx: 0,
          mode: unquote(mode)
        )

      assert {:ok, %{action: action}} = Episode.step(pid)
      assert action != nil
      before = Episode.inspect_state(pid)

      Switch.set(true)
      assert {:error, {:action_failed, why}} = Episode.step(pid)
      assert why =~ ~r/^Perceive: .*unreadable observation/
      assert Episode.inspect_state(pid) == before

      Switch.set(false)
      assert {answer, _} = Episode.step(pid)
      assert answer in [:ok, :done]
      assert Episode.inspect_state(pid).steps == 2
      Episode.stop(pid)
    end
  end

  test "a live agent that perceived but could not plan: the run stops until a reset" do
    world = Worlds.tiny_open_goal()

    {:ok, pid} =
      Episode.start_link(
        session_id: "s-107-plan",
        maze: world,
        blanket: Blanket.maze_default(),
        bundle: maze_bundle(world),
        agent_id: "agent-107-plan",
        max_steps: 5,
        goal_idx: 0,
        mode: :supervised,
        planner_mode: :sophisticated,
        # More policies than the planner accepts.
        planner_params: %{horizon: 40, tree_policy: "exhaustive"}
      )

    assert {:error, {:world_failed, {:agent_is_one_step_ahead, why}}} = Episode.step(pid)
    assert why =~ "SophisticatedPlan"
    assert {:error, {:world_failed, _}} = Episode.step(pid)

    assert %{steps: 0, history: [], world: %{pos: pos}} = Episode.inspect_state(pid)
    assert pos == world.start
    assert {:ok, :learning_kept} = Episode.reset(pid)
    Episode.stop(pid)
  end

  test "birdsong episode: the world stays and the run reports the failure" do
    bundle =
      AgentPlane.BundleBuilder.Birdsong.build(
        policy_depth: 1,
        action_selection: :argmax,
        softmax_temperature: 0.35
      )
      |> with_adapter(Birdsong)

    {:ok, world} = BirdsongCallResponse.start_link(motifs: [:a])
    {:ok, pid} = BirdsongEpisode.start_link(world_pid: world, bundle: bundle, max_steps: 6)

    assert {:ok, %{action: action}} = BirdsongEpisode.step(pid)
    assert action != nil
    before = BirdsongEpisode.snapshot(pid)

    Switch.set(true)
    assert {:error, {:action_failed, why}} = BirdsongEpisode.step(pid)
    assert why =~ "unreadable observation"
    assert BirdsongEpisode.snapshot(pid) == before
    assert BirdsongEpisode.run_until_response(pid, 3) == Map.put(before, :error, why)
    assert BirdsongEpisode.run_motif_sequence([:a], bundle).error =~ why

    Switch.set(false)
    assert BirdsongEpisode.run_motif_sequence([:a], bundle).error == nil
  end

  test "meadow episode: no bird moves and no tick is counted" do
    bundle =
      [width: 4, height: 4, preferred_token: :t1]
      |> AgentPlane.BundleBuilder.Meadow.simple()
      |> with_adapter(Meadow)

    {:ok, meadow} = BirdMeadow.start_link(width: 4, height: 4)

    birds = [
      %{agent_id: "a", position: {0, 0}, bundle: bundle},
      %{agent_id: "b", position: {3, 3}, bundle: bundle}
    ]

    {:ok, pid} = MeadowEpisode.start_link(meadow_pid: meadow, birds: birds, max_steps: 20)

    assert {:ok, [_, _]} = MeadowEpisode.step(pid)
    before = MeadowEpisode.snapshot(pid)

    Switch.set(true)
    assert {:error, {:action_failed, why}} = MeadowEpisode.step(pid)
    assert why =~ ~r/^[ab]: .*unreadable observation/
    assert MeadowEpisode.snapshot(pid) == before

    Switch.set(false)
    assert {:ok, [_, _]} = MeadowEpisode.step(pid)
    assert MeadowEpisode.snapshot(pid).steps == 2
  end
end
