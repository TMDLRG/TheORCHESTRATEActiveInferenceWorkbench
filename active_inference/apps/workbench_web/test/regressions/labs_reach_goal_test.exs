defmodule WorkbenchWeb.Regressions.LabsReachGoalTest do
  @moduledoc """
  The labs that send an agent to a goal did not get it there, for two reasons:

    * the world returned to its start between episodes but the agent still believed it stood
      on the goal, so it walked, and learned, from the wrong tile;
    * plans that end short of the goal were scored only by what they meet on the way, so an
      agent whose goal is further off than its horizon wandered.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.Runtime
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag timeout: 300_000

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp compile(slug, seed) do
    {:ok, %{spec: spec, world: world}} = RecipeSpec.build(slug)
    maze = Worlds.fetch(world)
    {:ok, bundle, opts} = SpecCompiler.compile(spec, maze, blanket: Blanket.maze_default())
    {maze, Map.put(bundle, :rng_seed, seed), SpecCompiler.episode_opts(opts)}
  end

  defp start(slug, seed \\ 0) do
    {maze, bundle, opts} = compile(slug, seed)

    {:ok, pid} =
      Episode.start_link(
        [
          session_id: "labs-goal-#{System.unique_integer([:positive])}",
          maze: maze,
          blanket: Blanket.maze_default(),
          bundle: bundle,
          agent_id: "labs-goal-#{System.unique_integer([:positive])}",
          goal_idx: SpecCompiler.goal_idx(maze),
          max_steps: Episode.max_steps(maze)
        ] ++ opts
      )

    {pid, maze}
  end

  defp run(pid) do
    case Episode.step(pid) do
      {:ok, _} -> run(pid)
      {:done, summary} -> summary
    end
  end

  # How sure the agent is of the tile it really stands on.
  defp belief_in_true_tile(pid, maze) do
    {c, r} = Episode.inspect_state(pid).world.pos
    {:ok, entry} = Episode.step(pid)
    Enum.at(entry.marginal_state_belief, r * maze.width + c)
  end

  test "the second episode starts with the agent knowing it is back at the start" do
    {pid, maze} = start("dirichlet-learn-a-matrix")
    assert run(pid).goal_reached?
    counts = :sys.get_state(pid).agent.state.bundle.dirichlet_a_counts

    :ok = Episode.reset_world(pid)
    assert :sys.get_state(pid).agent.state.bundle.dirichlet_a_counts == counts
    assert belief_in_true_tile(pid, maze) > 0.9
    Episode.stop(pid)
  end

  describe "an attached agent" do
    setup do
      {maze, bundle, opts} = compile("dirichlet-learn-a-matrix", 0)
      id = "labs-goal-attached-#{System.unique_integer([:positive])}"

      {:ok, _, _} =
        Runtime.start_tracked_agent(
          %{
            agent_id: id,
            spec_id: "recipe-dirichlet-learn-a-matrix",
            bundle: bundle,
            blanket: Blanket.maze_default(),
            goal_idx: SpecCompiler.goal_idx(maze)
          },
          source: :studio
        )

      on_exit(fn -> Runtime.stop_agent(id) end)
      %{id: id, maze: maze, opts: opts}
    end

    defp attach(ctx) do
      {:ok, pid, _} =
        Episode.attach([agent_id: ctx.id, world_id: ctx.maze.id, max_steps: 60] ++ ctx.opts)

      pid
    end

    test "begins a new episode on reset, on reset_world and in its next run", ctx do
      pid = attach(ctx)
      assert run(pid).goal_reached?
      {:ok, before} = Runtime.state(ctx.id)
      counts = before.agent.state.bundle.dirichlet_a_counts

      :ok = Episode.reset_world(pid)
      {:ok, srv} = Runtime.state(ctx.id)
      assert srv.agent.state.bundle.dirichlet_a_counts == counts
      assert belief_in_true_tile(pid, ctx.maze) > 0.9

      run(pid)
      assert {:ok, :learning_kept} = Episode.reset(pid)
      assert belief_in_true_tile(pid, ctx.maze) > 0.9

      run(pid)
      Episode.stop(pid)
      next = attach(ctx)
      assert belief_in_true_tile(next, ctx.maze) > 0.9
      Episode.stop(next)
    end
  end

  describe "a reset that does not complete" do
    # The tiny maze, unless told that its reset is broken.
    defmodule StuckWorld do
      @moduledoc false
      @behaviour WorldPlane.WorldBehaviour
      alias WorldPlane.Engine

      def id, do: :stuck_world
      def name, do: "Stuck"
      def blanket, do: Blanket.maze_default()
      def dims, do: %{n_obs: 640, n_states: 9}
      def boot(_), do: Engine.start_link(maze: Worlds.tiny_open_goal(), blanket: blanket())
      defdelegate current_observation(pid), to: Engine
      def step(pid, packet), do: Engine.apply_action(pid, packet)
      def terminal?(pid), do: Engine.peek(pid).terminal?
      defdelegate stop(pid), to: Engine

      def reset(pid) do
        case Application.get_env(:workbench_web, :stuck_world) do
          nil -> Engine.reset(pid)
          :raise -> raise "a bug in the world"
          refusal -> refusal
        end
      end
    end

    setup do
      old = Application.get_env(:world_plane, :behaviour_worlds, [])
      Application.put_env(:world_plane, :behaviour_worlds, [StuckWorld])

      {_, bundle, _} = compile("pomdp-tiny-corridor", 0)
      id = "labs-goal-stuck-#{System.unique_integer([:positive])}"

      {:ok, _, agent} =
        Runtime.start_tracked_agent(
          %{
            agent_id: id,
            spec_id: "recipe-pomdp-tiny-corridor",
            bundle: bundle,
            blanket: Blanket.maze_default(),
            goal_idx: 5
          },
          source: :studio
        )

      on_exit(fn ->
        Application.put_env(:world_plane, :behaviour_worlds, old)
        Application.delete_env(:workbench_web, :stuck_world)
        Application.delete_env(:workbench_web, :episode_step_budget_ms)
        Runtime.stop_agent(id)
      end)

      {:ok, pid, _} = Episode.attach(agent_id: id, world_id: :stuck_world, max_steps: 30)
      {:ok, _} = Episode.step(pid)
      %{id: id, pid: pid, agent: agent}
    end

    test "for a broken world stops the run, frees the agent, and can be tried again", ctx do
      for how <- [:raise, {:error, :busy}] do
        Application.put_env(:workbench_web, :stuck_world, how)
        assert {:error, {:world_failed, why} = reason} = Episode.reset(ctx.pid)
        refute match?({:world_failed, _}, why)
        assert {:error, ^reason} = Episode.step(ctx.pid)
        assert Registry.lookup(WorkbenchWeb.Episode.Leases, ctx.id) == []
      end

      Application.delete_env(:workbench_web, :stuck_world)
      assert {:ok, :learning_kept} = Episode.reset(ctx.pid)
      assert {:ok, _} = Episode.step(ctx.pid)
      Episode.stop(ctx.pid)
    end

    test "for a busy agent does not let the run go on from different places", ctx do
      Application.put_env(:workbench_web, :episode_step_budget_ms, 200)
      :sys.suspend(ctx.agent)
      assert {:error, {:agent_unavailable, _} = reason} = Episode.reset_world(ctx.pid)
      assert {:error, ^reason} = Episode.step(ctx.pid)

      :sys.resume(ctx.agent)
      Application.delete_env(:workbench_web, :episode_step_budget_ms)
      assert :ok = Episode.reset_world(ctx.pid)
      {:ok, entry} = Episode.step(ctx.pid)
      assert Enum.at(entry.marginal_state_belief, 3) > 0.9, "not back on the start tile"
      Episode.stop(ctx.pid)
    end
  end

  # All ran out of their 168 steps in part of their runs, or took about 100.
  for {slug, episodes} <- [
        {"pomdp-forked-epistemic-win", 1},
        {"dirichlet-learn-and-plan-simultaneously", 2},
        {"sophisticated-plan-tree-search", 1}
      ] do
    test "#{slug} reaches the goal, every time" do
      {pid, _} = start(unquote(slug))

      for episode <- 1..unquote(episodes) do
        if episode > 1, do: :ok = Episode.reset_world(pid)
        summary = run(pid)
        assert summary.goal_reached?, "episode #{episode}"
        assert summary.steps <= 84, "episode #{episode}: #{summary.steps} steps"
      end

      Episode.stop(pid)
    end
  end

  describe "recipe settings" do
    defp opts(runtime), do: Loader.runtime_opts(%{"runtime" => runtime})

    test "lookahead and the learners' prior weight reach the engine" do
      recipe = Loader.get("dirichlet-learn-a-matrix")
      recipe = put_in(recipe, ["runtime", "lookahead"], 17)
      recipe = put_in(recipe, ["runtime", "dirichlet_prior_concentration"], 42)
      {:ok, %{spec: spec, world: world}} = RecipeSpec.from_recipe(recipe)

      {:ok, bundle, agent_opts} =
        SpecCompiler.compile(spec, Worlds.fetch(world), blanket: Blanket.maze_default())

      assert bundle.lookahead == 17

      assert agent_opts[:learner_params][AgentPlane.Actions.DirichletUpdateA].prior_concentration ==
               42.0
    end

    test "the Builder cannot exceed the look-ahead limit" do
      {:ok, %{spec: spec, world: world}} = RecipeSpec.build("dirichlet-learn-a-matrix")

      nodes =
        for n <- spec.topology.nodes,
            do: if(n.type == "plan", do: put_in(n.params["lookahead"], 1_000_000), else: n)

      assert {:error, {:invalid_bundle, [why]}} =
               SpecCompiler.compile(put_in(spec.topology.nodes, nodes), Worlds.fetch(world),
                 blanket: Blanket.maze_default()
               )

      assert why =~ "lookahead"
    end

    test "preferences are written by what is seen" do
      {:ok, %{opts: opts}} =
        opts(%{
          "preferences" => [
            %{"logit" => 3, "goal" => true},
            %{"logit" => 5, "walls" => ["north", "east", "west"]},
            %{"logit" => -1, "wall_hit" => true}
          ]
        })

      c = opts[:c_preference_override]

      at = fn sig, goal?, hit? ->
        Enum.at(c, AgentPlane.ObsAdapter.obs_index(sig, goal?, hit?))
      end

      assert length(c) == AgentPlane.ObsAdapter.n_obs()
      assert at.(0, false, false) == 0.0
      assert at.(0, true, false) == 3.0
      assert at.(11, false, false) == 5.0
      assert at.(11, true, true) == 7.0
      assert at.(15, false, true) == -1.0
    end

    test "bad values are refused" do
      for bad <- [
            %{"lookahead" => -1},
            %{"lookahead" => 2.5},
            %{"lookahead" => 201},
            %{"lookahead" => "30"},
            %{"dirichlet_prior_concentration" => 0},
            %{"preferences" => []},
            %{"preferences" => [%{"walls" => ["north"]}]},
            %{"preferences" => [%{"logit" => 1, "walls" => ["up"]}]},
            %{"preferences" => [%{"logit" => 1, "goal" => "yes"}]},
            %{"preferences" => [%{"logit" => 1, "tile" => 3}]},
            %{
              "preferences" => [%{"logit" => 1}],
              "c_preference_override" => List.duplicate(0.0, 640)
            }
          ] do
        assert {:error, why} = opts(bad)
        assert is_binary(why)
      end
    end
  end
end
