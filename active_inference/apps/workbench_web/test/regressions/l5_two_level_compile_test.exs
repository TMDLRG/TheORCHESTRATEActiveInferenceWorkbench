Code.require_file("../../../agent_plane/test/support/two_level_helper.exs", __DIR__)

defmodule WorkbenchWeb.Regressions.L5TwoLevelCompileTest do
  @moduledoc """
  How `WorkbenchWeb.SpecCompiler` builds the two-level L5 agent
  (`docs/decisions/l5-two-level-model.md`, section 2, "Build contract"): when a spec is
  two-level, what the example compiles to, what is refused, the agent's blanket, and that
  the wire is honoured only while `WorldModels.Spec.TwoLevelRelease` says so.

  Compiling is not running: nothing here takes a step.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.TwoLevelFixture, as: Fixture
  alias SharedContracts.Blanket
  alias WorkbenchWeb.{SpecCompiler, SpecErrors}
  alias WorldModels.Seeds
  alias WorldModels.Spec.TwoLevelRelease
  alias WorldPlane.{Regions, Worlds}

  @moduletag timeout: 600_000
  @l5 "example-l5-hierarchical-composition"

  # The two-level tests need the release switch at :two_level; at :design_only they are
  # skipped (and reported as skipped), not silently passed.
  @two_level_only if TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp l5, do: Seeds.Examples.fetch(@l5)

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  defp model(bundle), do: Map.drop(bundle, [:bundle_id, :spec_id])

  defp with_nodes(spec, fun),
    do: %{spec | topology: %{spec.topology | nodes: fun.(spec.topology.nodes)}}

  defp add(spec, nodes, edges) do
    %{
      spec
      | topology: %{
          spec.topology
          | nodes: spec.topology.nodes ++ nodes,
            edges: spec.topology.edges ++ edges
        }
    }
  end

  defp params(spec, type, params) do
    with_nodes(spec, fn nodes ->
      Enum.map(nodes, fn n ->
        if n.type == type, do: %{n | params: Map.merge(n.params, params)}, else: n
      end)
    end)
  end

  defp without_wire(spec) do
    edges = Enum.reject(spec.topology.edges, &(&1.from_node == "n_meta"))
    %{spec | topology: %{spec.topology | edges: edges}}
  end

  describe "the L5 example" do
    @describetag skip: @two_level_only

    test "compiles to the two-level model on every maze without a hidden context" do
      for maze <- Fixture.mazes() do
        assert SpecCompiler.two_level?(l5())
        assert {:ok, bundle, agent_opts} = SpecCompiler.compile(l5(), maze)
        assert TwoLevel.two_level?(bundle)
        assert bundle.spec_id == @l5
        assert bundle.dims.n_states == maze.width * maze.height
        assert bundle.dims.n_obs == 64 * Regions.count(Regions.partition(maze))
        assert bundle.lookahead == 0
        assert bundle.softmax_temperature == 1.0

        assert agent_opts == [
                 planner: :hierarchical,
                 planner_params: %{},
                 extra_actions: [],
                 perceive_params: %{}
               ]

        assert SpecCompiler.episode_opts(agent_opts)[:planner_mode] == :hierarchical

        # The gates of apps/agent_plane/test/two_level use this fixture: it IS the
        # compiled example.
        assert digest(model(bundle)) == digest(model(Fixture.bundle(maze, spec_id: @l5))),
               "#{maze.id}"
      end
    end

    test "is the same model when compiled twice, apart from the id a compile mints" do
      maze = Worlds.corridor_turns()
      {:ok, a, _} = SpecCompiler.compile(l5(), maze)
      {:ok, b, _} = SpecCompiler.compile(l5(), maze)
      refute a.bundle_id == b.bundle_id
      assert Map.delete(a, :bundle_id) == Map.delete(b, :bundle_id)
    end

    test "a saved copy with the old knobs and the stored lookahead compiles to the same model" do
      maze = Worlds.corridor_turns()
      {:ok, seed, opts} = SpecCompiler.compile(l5(), maze)
      assert l5().bundle_params.lookahead == 30

      old =
        l5()
        |> params("meta_agent", %{"sector_count" => 4, "macro_horizon" => 3})
        |> params("sub_agent", %{"micro_horizon" => 2})

      assert SpecCompiler.validate(old) == :ok
      assert {:ok, bundle, ^opts} = SpecCompiler.compile(old, maze)
      assert model(bundle) == model(seed)

      without = %{l5() | bundle_params: Map.delete(l5().bundle_params, :lookahead)}
      assert {:ok, bundle, ^opts} = SpecCompiler.compile(without, maze)
      assert model(bundle) == model(seed)
    end

    test "preference_strength on the canvas sets both levels" do
      maze = Worlds.corridor_turns()
      spec = %{l5() | bundle_params: %{l5().bundle_params | preference_strength: 2.0}}
      {:ok, bundle, _} = SpecCompiler.compile(spec, maze)

      assert model(bundle) ==
               model(Fixture.bundle(maze, spec_id: @l5, preference_strength: 2.0))
    end

    test "its agent blanket carries the region channel, sized for the maze" do
      for maze <- Fixture.mazes() do
        count = Regions.count(Regions.partition(maze))
        assert {:ok, blanket} = SpecCompiler.agent_blanket(l5(), maze)
        assert :region in blanket.observation_channels
        assert blanket.channel_specs.region.values == {:int, count}
        assert blanket == Fixture.blanket(maze)
      end

      # The spec's own blanket, and every one-level spec's agent blanket, have no region.
      {:ok, plain} = SpecCompiler.blanket(l5())
      refute :region in plain.observation_channels
      refute :region in Blanket.maze_default().observation_channels
      l1 = Seeds.Examples.fetch("example-l1-hello-pomdp")
      assert SpecCompiler.agent_blanket(l1, Worlds.corridor_turns()) == SpecCompiler.blanket(l1)
    end
  end

  describe "when a spec is two-level" do
    @describetag skip: @two_level_only

    test "only with the wire from the upper block's preference to the lower block's" do
      maze = Worlds.corridor_turns()
      refute SpecCompiler.two_level?(without_wire(l5()))
      {:ok, flat, opts} = SpecCompiler.compile(without_wire(l5()), maze)
      refute TwoLevel.two_level?(flat)
      assert opts[:planner] == :naive
      assert flat.lookahead == 30

      # The upper block's output wired into an assembler's C instead validates today
      # and is ignored; it stays ignored.
      elsewhere =
        l5()
        |> without_wire()
        |> add([], [
          %{from_node: "n_meta", from_port: "preference", to_node: "n_sub_asm", to_port: "C"}
        ])

      refute SpecCompiler.two_level?(elsewhere)
      assert {:ok, bundle, _} = SpecCompiler.compile(elsewhere, maze)
      assert Map.drop(bundle, [:bundle_id]) == Map.drop(flat, [:bundle_id])

      refute SpecCompiler.two_level?(Seeds.Examples.fetch("example-l1-hello-pomdp"))
    end
  end

  describe "what a two-level spec may not have" do
    @describetag skip: @two_level_only

    defp refused(spec, maze \\ Worlds.corridor_turns()) do
      assert {:error, {:two_level_unsupported, reason} = error} =
               SpecCompiler.compile(spec, maze)

      assert SpecErrors.text(error) =~ "two-level", inspect(reason)
      reason
    end

    test "each is refused with a sentence" do
      learner = %{id: "x_learn", type: "dirichlet_a_learner", params: %{}}

      learner_edge = %{
        from_node: "n_sub_asm",
        from_port: "bundle",
        to_node: "x_learn",
        to_port: "bundle"
      }

      plan = %{id: "x_plan", type: "plan", params: %{}}

      plan_edge = %{
        from_node: "n_sub_asm",
        from_port: "bundle",
        to_node: "x_plan",
        to_port: "bundle"
      }

      soph = %{plan | type: "sophisticated_planner"}
      epi = %{id: "x_plan", type: "epistemic_preference", params: %{}}
      pref = %{id: "x_c", type: "preference_vector", params: %{"epistemic_only?" => true}}
      pref_edge = %{from_node: "x_c", from_port: "C", to_node: "n_sub_asm", to_port: "C"}
      meta2 = %{id: "x_meta", type: "meta_agent", params: %{}}

      meta2_edge = %{
        from_node: "x_meta",
        from_port: "preference",
        to_node: "n_sub",
        to_port: "preference"
      }

      l5 = l5()

      assert refused(%{l5 | archetype_id: "dirichlet_pomdp"}) == :archetype
      assert refused(%{l5 | archetype_id: "hmm"}) == :archetype
      assert refused(add(l5, [learner], [learner_edge])) == :learners

      assert refused(%{l5 | bundle_params: Map.put(l5.bundle_params, :learning_enabled, true)}) ==
               :learners

      assert refused(add(l5, [soph], [plan_edge])) == :planner
      assert refused(add(l5, [plan], [plan_edge])) == :plan_block
      assert refused(add(l5, [epi], [plan_edge])) == :epistemic
      assert refused(add(l5, [pref], [pref_edge])) == :epistemic

      assert refused(%{
               l5
               | bundle_params:
                   Map.put(l5.bundle_params, :c_preference_override, List.duplicate(0.0, 640))
             }) ==
               :preference_override

      assert refused(%{
               l5
               | bundle_params:
                   Map.put(l5.bundle_params, :precision_vector, List.duplicate(1.0, 640))
             }) ==
               :preference_override

      assert refused(params(l5, "likelihood_matrix", %{"init" => "uniform"})) == :custom_matrix
      assert refused(params(l5, "transition_matrix", %{"init" => "identity"})) == :custom_matrix
      assert refused(params(l5, "prior_vector", %{"init" => "uniform"})) == :start
      # A point mass on a wall tile (tile 0 of corridor_turns).
      assert refused(params(l5, "prior_vector", %{"init" => "point_mass", "point_mass_idx" => 0})) ==
               :start

      assert refused(%{l5 | bundle_params: Map.put(l5.bundle_params, :d_prior, :uniform)}) ==
               :start

      assert refused(put_in(l5.blanket.action_vocabulary, [:move_east, :move_west])) == :moves
      assert refused(l5, Worlds.cue_t_maze()) == :cue_maze
      assert refused(add(l5, [meta2], [meta2_edge])) == :upper_blocks
    end

    test "a point mass on one open tile is a start" do
      maze = Worlds.corridor_turns()
      open = Fixture.idx(maze, {2, 1})
      spec = params(l5(), "prior_vector", %{"init" => "point_mass", "point_mass_idx" => open})
      assert {:ok, bundle, _} = SpecCompiler.compile(spec, maze)
      assert Enum.at(bundle.d, open) == 1.0
      assert bundle.two_level.start_region == bundle.two_level.region_of[open]
    end

    test "a maze whose likelihood would pass 1,000,000 entries is refused before it is built" do
      rows =
        ["S" <> String.duplicate(".", 20)] ++
          List.duplicate(String.duplicate(".", 21), 19) ++ [String.duplicate(".", 20) <> "G"]

      {:ok, big} = WorldPlane.Maze.new(:big, "big", rows, "21 x 21, open")

      {us, result} = :timer.tc(fn -> SpecCompiler.compile(l5(), big) end)
      assert result == {:error, {:two_level_unsupported, :size}}
      assert us < 5_000_000
      assert SpecErrors.text({:two_level_unsupported, :size}) =~ "1,000,000"
    end
  end

  @tag skip:
         if(TwoLevelRelease.two_level?(),
           do: "WorldModels.Spec.TwoLevelRelease is at :two_level",
           else: false
         )
  test "with the release switch at :design_only the wire is drawn, not executed" do
    maze = Worlds.corridor_turns()
    refute SpecCompiler.two_level?(l5())
    {:ok, bundle, opts} = SpecCompiler.compile(l5(), maze)
    refute TwoLevel.two_level?(bundle)
    assert opts[:planner] == :naive
    assert SpecCompiler.agent_blanket(l5(), maze) == SpecCompiler.blanket(l5())
  end
end
