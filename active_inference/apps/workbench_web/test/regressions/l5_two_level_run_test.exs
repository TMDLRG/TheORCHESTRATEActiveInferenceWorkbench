defmodule WorkbenchWeb.Regressions.L5TwoLevelRunTest do
  @moduledoc """
  The two-level L5 agent in the three run modes of `WorkbenchWeb.Episode`
  (`docs/decisions/l5-two-level-model.md`, section 3): T-modes, T-attach, T-episode, the
  one-region case, and the 0.99 refusal as a typed error in every mode.

  Runs of more than one step use `corridor_turns` (and `tiny_open_goal` for one region);
  nothing here prints or asserts arrival at the goal, and nothing steps in
  `hierarchical_maze`, `forked_paths` or `deceptive_dead_end` (section 3, "No preview of
  the experiment"): T-attach checks acceptance without stepping.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.{HaltOnError, Runtime}
  alias AgentPlane.BundleBuilder.TwoLevel
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.Seeds
  alias WorldModels.Spec.TwoLevelRelease
  alias WorldPlane.Worlds

  @moduletag timeout: 600_000
  @moduletag :capture_log
  @l5 "example-l5-hierarchical-composition"

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  # The two-level tests need the release switch at :two_level; at :design_only they are
  # skipped (and reported as skipped), not silently passed.
  @two_level_only if TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp unique(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  # The compiled example for `maze`, deterministic (:argmax) unless told otherwise.
  defp compiled(maze, change \\ & &1) do
    spec = Seeds.Examples.fetch(@l5)
    {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, maze)
    {:ok, blanket} = SpecCompiler.agent_blanket(spec, maze)

    %{
      maze: maze,
      bundle: change.(Map.put(bundle, :action_selection, :argmax)),
      blanket: blanket,
      opts: SpecCompiler.episode_opts(agent_opts)
    }
  end

  defp start(%{maze: maze} = c, mode, max_steps) when mode in [:pure, :supervised] do
    id = unique("l5-#{mode}")

    {:ok, pid} =
      Episode.start_link(
        [
          session_id: id,
          agent_id: id,
          maze: maze,
          blanket: c.blanket,
          bundle: c.bundle,
          max_steps: max_steps,
          goal_idx: SpecCompiler.goal_idx(maze),
          mode: mode
        ] ++ c.opts
      )

    on_exit(fn -> Episode.stop(pid) end)
    {pid, id}
  end

  defp start(%{maze: maze} = c, :attached, max_steps) do
    id = tracked(c)
    # No planner options: the planner follows the bundle.
    {:ok, pid, _session} = Episode.attach(agent_id: id, world_id: maze.id, max_steps: max_steps)
    on_exit(fn -> Episode.stop(pid) end)
    {pid, id}
  end

  defp tracked(%{maze: maze} = c) do
    id = unique("l5-attached")

    {:ok, _instance, _pid} =
      Runtime.start_tracked_agent(
        %{
          agent_id: id,
          spec_id: @l5,
          bundle: c.bundle,
          blanket: c.blanket,
          goal_idx: SpecCompiler.goal_idx(maze)
        },
        source: :studio,
        world_id: maze.id
      )

    on_exit(fn -> Runtime.stop_agent(id) end)
    id
  end

  defp agent_state(pid, _id, :pure), do: :sys.get_state(pid).agent.state

  defp agent_state(_pid, id, _mode) do
    {:ok, server} = Runtime.state(id)
    server.agent.state
  end

  @tag skip: @two_level_only
  test "T-modes: pure, supervised and attached runs take the same actions under :argmax, and each ran an upper step" do
    c = compiled(Worlds.corridor_turns())

    runs =
      for mode <- [:pure, :supervised, :attached], into: %{} do
        {pid, id} = start(c, mode, 3)

        entries =
          for _ <- 1..3 do
            assert {:ok, entry} = Episode.step(pid)
            entry
          end

        # The planner followed the bundle in every mode.
        assert :sys.get_state(pid).planner_mode == :hierarchical
        assert hd(entries).upper.ran?
        assert Enum.all?(entries, &(length(&1.upper.message) == c.bundle.two_level.n_regions))
        assert agent_state(pid, id, mode).upper != nil

        {mode,
         Enum.map(
           entries,
           &{&1.action, &1.marginal_state_belief, &1.policy_posterior, &1.upper.message}
         )}
      end

    assert runs.pure == runs.supervised
    assert runs.pure == runs.attached
  end

  @tag skip: @two_level_only
  test "T-episode: reset and a new episode clear the upper state, and the next tick computes m anew" do
    c = compiled(Worlds.corridor_turns())

    for mode <- [:pure, :supervised, :attached] do
      {pid, id} = start(c, mode, 4)
      assert agent_state(pid, id, mode).upper == nil
      assert {:ok, first} = Episode.step(pid)
      assert {:ok, _} = Episode.step(pid)
      assert agent_state(pid, id, mode).upper != nil

      # The next episode in the same maze.
      assert :ok = Episode.reset_world(pid)
      state = agent_state(pid, id, mode)
      assert state.upper == nil
      assert state.t == -1
      assert TwoLevel.two_level?(state.bundle)
      assert state.bundle.c == c.bundle.c

      assert {:ok, again} = Episode.step(pid)
      assert again.upper.ran?
      assert again.upper.updated_t == 0
      assert again.upper.message == first.upper.message

      # A reset.
      assert Episode.reset(pid) in [:ok, {:ok, :learning_kept}]
      assert agent_state(pid, id, mode).upper == nil
      assert {:ok, once_more} = Episode.step(pid)
      assert once_more.upper.ran?
    end
  end

  @tag skip: @two_level_only
  test "T-attach: Studio accepts a two-level agent in its own maze and refuses one built for another, without stepping" do
    forked = compiled(Worlds.forked_paths())
    id = tracked(forked)

    assert Episode.check_compatibility(id, :forked_paths) == :ok
    # Same size, other walls (and so another region map).
    assert {:error, {:structure, %{world: :deceptive_dead_end}}} =
             Episode.check_compatibility(id, :deceptive_dead_end)

    assert {:error, {:dims, _}} = Episode.check_compatibility(id, :corridor_turns)

    assert {:error, {:structure, _}} =
             Episode.attach(agent_id: id, world_id: :deceptive_dead_end, max_steps: 5)

    assert {:ok, pid, _session} =
             Episode.attach(agent_id: id, world_id: :forked_paths, max_steps: 5)

    state = :sys.get_state(pid)
    assert state.planner_mode == :hierarchical
    assert state.steps == 0
    :ok = Episode.stop(pid)

    # A one-level agent built for the same maze is still accepted there, and a
    # two-level agent is not taken for one.
    l1 = Seeds.Examples.fetch("example-l1-hello-pomdp")
    {:ok, flat, _} = SpecCompiler.compile(l1, Worlds.forked_paths())
    {:ok, blanket} = SpecCompiler.agent_blanket(l1, Worlds.forked_paths())
    flat_id = tracked(%{maze: Worlds.forked_paths(), bundle: flat, blanket: blanket})
    assert Episode.check_compatibility(flat_id, :forked_paths) == :ok
  end

  @tag skip: @two_level_only
  test "one region (tiny_open_goal): the example compiles and runs" do
    c = compiled(Worlds.tiny_open_goal())
    assert c.bundle.two_level.n_regions == 1
    {pid, _id} = start(c, :pure, 4)
    assert {:ok, entry} = Episode.step(pid)
    assert entry.upper.message == [1.0]
    assert entry.action in c.blanket.action_vocabulary
  end

  @tag skip: @two_level_only
  test "T-certain: below 0.99 the step is refused with the typed error in every run mode" do
    maze = Worlds.corridor_turns()
    idx = fn {col, row} -> row * maze.width + col end
    # The start tile and a tile of another region that looks the same (walls north,
    # south and west): the region report alone leaves the agent about 0.94 sure.
    split = fn bundle ->
      d =
        for s <- 0..(length(bundle.d) - 1),
            do: Map.get(%{idx.({1, 1}) => 0.3, idx.({1, 3}) => 0.7}, s, 0.0)

      %{bundle | d: d}
    end

    c = compiled(maze, split)

    {pid, _} = start(c, :pure, 3)
    assert {:error, {:action_failed, why}} = Episode.step(pid)
    assert why =~ "sure which region it is in"
    assert :sys.get_state(pid).steps == 0

    for mode <- [:supervised, :attached] do
      {pid, id} = start(c, mode, 3)
      assert {:error, {:world_failed, {:agent_is_one_step_ahead, why}}} = Episode.step(pid)
      assert why =~ "sure which region it is in", inspect(mode)

      # Straight through the runtime: a Jido error, not a string or a crash.
      assert {:error, error} = Runtime.hierarchical_plan(id, %{})
      assert is_exception(error)
      assert inspect(error.__struct__) =~ ~r/^Jido\..*Error/
      assert HaltOnError.explain(error) =~ "it is at least 0.99 sure"
    end
  end

  @tag skip: @two_level_only
  test "the planner follows the bundle: a naive or sophisticated request still plans two levels" do
    c = compiled(Worlds.corridor_turns())

    for requested <- [:naive, :sophisticated] do
      {pid, _} = start(%{c | opts: Keyword.put(c.opts, :planner_mode, requested)}, :pure, 2)
      assert :sys.get_state(pid).planner_mode == :hierarchical
      assert {:ok, entry} = Episode.step(pid)
      assert entry.upper.ran?
    end
  end

  test "a one-level agent is untouched: no upper state, and a hierarchical request falls back to Plan" do
    maze = Worlds.corridor_turns()
    spec = Seeds.Examples.fetch("example-l1-hello-pomdp")
    {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, maze)
    {:ok, blanket} = SpecCompiler.agent_blanket(spec, maze)
    refute :region in blanket.observation_channels

    c = %{
      maze: maze,
      bundle: bundle,
      blanket: blanket,
      opts: Keyword.put(SpecCompiler.episode_opts(agent_opts), :planner_mode, :hierarchical)
    }

    {pid, _} = start(c, :pure, 2)
    assert :sys.get_state(pid).planner_mode == :naive
    assert {:ok, entry} = Episode.step(pid)
    refute Map.has_key?(entry, :upper)
    assert :sys.get_state(pid).agent.state.upper == nil
  end
end
