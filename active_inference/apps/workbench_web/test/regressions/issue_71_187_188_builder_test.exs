defmodule WorkbenchWeb.Regressions.Issue71And187And188Test do
  @moduledoc """
  #71  Instantiate ignored the canvas, booleans could not be switched on, every
       Save minted a new spec id behind a stale URL.
  #187 the compiler ignored A/B/C/D settings and the saved blanket, and obeyed
       blocks that were not wired.
  #188 Save reset a loaded spec to the archetype defaults.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}
  alias AgentPlane.Runtime
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, Archetypes, EventLog.Setup, Seeds, Spec}
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [71, 187, 188]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn(owner \\ "owner-bl-0123456789abcdef"),
    do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner})

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp example(id), do: elem(AgentRegistry.fetch_spec(id), 1)

  defp instantiate(view) do
    assert {:error, {:live_redirect, %{to: "/glass/agent/" <> agent_id}}} =
             render_hook(view, "instantiate", %{})

    on_exit(fn -> Runtime.stop_agent(agent_id) end)
    {:ok, srv} = Runtime.state(agent_id)
    {agent_id, srv.agent.state}
  end

  describe "#71 Instantiate" do
    test "runs the composed spec in the chosen world, not a fixed 3x3 maze" do
      {:ok, view, _} = live(conn(), "/builder/new")
      render_hook(view, "seed_archetype", %{"archetype_id" => "dirichlet_pomdp"})
      render_hook(view, "select_node", %{"id" => "n_bundle"})

      render_hook(view, "update_node_params", %{
        "n_bundle" => %{"horizon" => "2", "policy_depth" => "2", "preference_strength" => "4.0"}
      })

      render_hook(view, "save_spec", %{})
      render_change(element(view, "#builder-world"), %{"world_id" => "forked_paths"})
      {agent_id, state} = instantiate(view)

      maze = Worlds.forked_paths()
      assert state.bundle.dims.n_states == maze.width * maze.height
      assert state.goal_idx == SpecCompiler.goal_idx(maze)
      assert state.bundle.horizon == 2
      assert length(state.bundle.policies) == 16
      assert state.bundle.learning_enabled, "the learner blocks never reached the agent"
      # ... and the agent fits that world.
      assert :ok = Episode.check_compatibility(agent_id, :forked_paths)
    end

    test "is refused while the canvas is invalid or differs from the saved spec" do
      {:ok, view, _} = live(conn(), "/builder/new")
      render_hook(view, "seed_archetype", %{"archetype_id" => "pomdp_maze"})
      render_hook(view, "save_spec", %{})
      render_hook(view, "delete_node", %{"id" => "n_act"})

      assert render_hook(view, "instantiate", %{}) =~ "not saved"
      render_hook(view, "save_spec", %{})
      assert render_hook(view, "instantiate", %{}) =~ "A act block is required"
    end

    test "works straight from an unchanged seeded example, also after a canvas round trip" do
      {:ok, view, _} = live(conn(), "/builder/example-l3-sophisticated-planner")

      # What the JS hook sends back: JSON, with 4.0 turned into 4.
      echo =
        example("example-l3-sophisticated-planner").topology
        |> Map.take([:nodes, :edges])
        |> Jason.encode!()
        |> String.replace("4.0", "4")
        |> Jason.decode!()

      render_hook(view, "topology_changed", %{"topology" => echo})
      {_, state} = instantiate(view)
      assert state.spec_id == "example-l3-sophisticated-planner"
      assert state.bundle.horizon == 4
    end

    test "an impossible size is an error on the page, not a crash" do
      {:ok, view, _} = live(conn(), "/builder/new")
      render_hook(view, "seed_archetype", %{"archetype_id" => "pomdp_maze"})
      render_hook(view, "select_node", %{"id" => "n_bundle"})

      render_hook(view, "update_node_params", %{
        "n_bundle" => %{"horizon" => "20", "policy_depth" => "20"}
      })

      render_hook(view, "save_spec", %{})
      assert render_hook(view, "instantiate", %{}) =~ "policy_depth 20 exceeds"
    end
  end

  describe "#71 inspector and Save" do
    test "a checkbox can be switched on and off through the real form" do
      {:ok, view, _} = live(conn(), "/builder/example-l1-hello-pomdp")
      render_hook(view, "select_node", %{"id" => "n_c"})
      form = element(view, ".inspector form")

      only? = fn ->
        Enum.find(assigns(view).topology.nodes, &(&1.id == "n_c")).params["epistemic_only?"]
      end

      render_change(form, %{"n_c" => %{"epistemic_only?" => "true"}})
      assert only?.() == true
      assert render(form) =~ "checked"
      render_change(form, %{"n_c" => %{"epistemic_only?" => "false"}})
      assert only?.() == false
    end

    test "other edits keep a stored matrix, and a broken one does not replace it" do
      {:ok, view, _} = live(conn(), "/builder/example-l1-hello-pomdp")
      render_hook(view, "select_node", %{"id" => "n_a"})
      form = element(view, ".inspector form")
      cells = fn -> Enum.find(assigns(view).topology.nodes, &(&1.id == "n_a")).params["cells"] end

      render_change(form, %{"n_a" => %{"cells" => "[[1.0, 0.0], [0.0, 1.0]]"}})
      assert cells.() == [[1.0, 0.0], [0.0, 1.0]]
      render_change(form, %{"n_a" => %{"init" => "uniform"}})
      assert cells.() == [[1.0, 0.0], [0.0, 1.0]]
      assert render_change(form, %{"n_a" => %{"cells" => "[[1.0, "}}) =~ "expected a JSON"
      assert cells.() == [[1.0, 0.0], [0.0, 1.0]]
    end

    test "Save keeps one id and puts it in the URL; reopening shows the last save" do
      {:ok, view, _} = live(conn(), "/builder/new")
      render_hook(view, "seed_archetype", %{"archetype_id" => "pomdp_maze"})
      render_hook(view, "save_spec", %{})
      id = assigns(view).spec.id
      assert_patch(view, "/builder/#{id}")

      render_hook(view, "add_node", %{"type" => "equation"})
      render_hook(view, "save_spec", %{})
      assert assigns(view).spec.id == id

      {:ok, again, _} = live(conn(), "/builder/#{id}")
      assert length(assigns(again).topology.nodes) == 5
    end

    test "Save forks a seeded example and another browser's spec" do
      {:ok, view, _} = live(conn(), "/builder/example-l1-hello-pomdp")
      render_hook(view, "save_spec", %{})
      mine = assigns(view).spec.id
      refute mine == "example-l1-hello-pomdp"
      assert example("example-l1-hello-pomdp").created_by == "seed/examples"

      {:ok, other, _} = live(conn("owner-other-0123456789abcdef"), "/builder/#{mine}")
      render_hook(other, "save_spec", %{})
      refute assigns(other).spec.id == mine
    end
  end

  test "#188 load -> save keeps every example's parameters, blanket, equations and hash" do
    for id <- Seeds.Examples.ids() do
      {:ok, view, _} = live(conn(), "/builder/#{id}")
      render_hook(view, "save_spec", %{})
      saved = assigns(view).spec
      original = example(id)

      for key <- [:bundle_params, :blanket, :primary_equation_ids, :family_id, :archetype_id] do
        assert Map.get(saved, key) == Map.get(original, key), "#{id} lost #{key}"
      end

      assert saved.hash == original.hash, id
    end
  end

  describe "#187 compiler" do
    @maze Worlds.tiny_open_goal()

    defp configure(spec, node_id, params) do
      nodes =
        Enum.map(spec.topology.nodes, fn n ->
          if n.id == node_id, do: %{n | params: Map.merge(n.params, params)}, else: n
        end)

      put_in(spec.topology.nodes, nodes)
    end

    defp l1, do: example("example-l1-hello-pomdp")

    defp model(spec) do
      {:ok, bundle, _} = SpecCompiler.compile(spec, @maze)
      Map.drop(bundle, [:bundle_id])
    end

    test "every visible A/B/C/D/plan setting changes the bundle; equal settings do not" do
      base = model(l1())
      assert base == model(l1())

      for {node, params} <- [
            {"n_a", %{"init" => "uniform"}},
            {"n_a", %{"init" => "identity_like"}},
            {"n_a", %{"init" => "random"}},
            {"n_b", %{"init" => "identity"}},
            {"n_b", %{"init" => "uniform"}},
            {"n_c", %{"goal_weight" => 1.0}},
            {"n_c", %{"epistemic_only?" => true}},
            {"n_d", %{"init" => "uniform"}},
            {"n_d", %{"init" => "point_mass", "point_mass_idx" => 8}},
            {"n_d", %{"init" => "custom", "cells" => Enum.map(1..9, & &1)}},
            {"n_plan", %{"temperature" => 2.0}}
          ] do
        changed = model(configure(l1(), node, params))
        assert changed != base, "#{node} #{inspect(params)} had no effect"
        # ... and it is still a model: columns of A and B and D sum to 1.
        for m <- [changed.a | Map.values(changed.b)], col <- Enum.zip_with(m, & &1) do
          assert_in_delta Enum.sum(col), 1.0, 1.0e-9
        end

        assert_in_delta Enum.sum(changed.d), 1.0, 1.0e-9
      end
    end

    test "bad D / A settings are compile errors" do
      assert {:error, {:invalid_matrix, :d}} =
               l1()
               |> configure("n_d", %{"init" => "point_mass", "point_mass_idx" => 99})
               |> SpecCompiler.compile(@maze)

      not_stochastic = for _ <- 1..640, do: List.duplicate(1.0, 9)

      assert {:error, {:invalid_matrix, :a}} =
               l1()
               |> configure("n_a", %{"init" => "custom", "cells" => not_stochastic})
               |> SpecCompiler.compile(@maze)
    end

    test "unwired blocks change nothing" do
      orphans = [
        %{id: "o1", type: "sophisticated_planner", params: %{}},
        %{id: "o2", type: "epistemic_preference", params: %{"pragmatic_weight" => 0.0}},
        %{id: "o3", type: "likelihood_matrix", params: %{"init" => "uniform"}},
        %{id: "o4", type: "dirichlet_a_learner", params: %{}}
      ]

      spec = update_in(l1().topology.nodes, &(orphans ++ &1))
      assert model(spec) == model(l1())
      assert {:ok, _, opts} = SpecCompiler.compile(spec, @maze)
      assert opts[:planner] == :naive
      assert opts[:extra_actions] == []
    end

    test "the saved blanket's action vocabulary is compiled" do
      spec = put_in(l1().blanket.action_vocabulary, [:move_east, :move_west])
      {:ok, bundle, _} = SpecCompiler.compile(spec, @maze)
      assert bundle.actions == [:move_east, :move_west]
      assert length(bundle.policies) == 8

      bad = put_in(l1().blanket.action_vocabulary, [:teleport])
      assert {:error, {:invalid_blanket, [:teleport]}} = SpecCompiler.compile(bad, @maze)
    end

    test "wired learners and perceive settings reach the Episode with their parameters" do
      spec =
        example("example-l4-dirichlet-learner")
        |> Map.put(:archetype_id, "pomdp_maze")
        |> configure("n_dir_a", %{"learning_rate" => 0.25})
        |> configure("n_perceive", %{"n_iters" => 3})

      {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, @maze, horizon: 2, policy_depth: 2)
      opts = SpecCompiler.episode_opts(agent_opts)
      assert opts[:extra_actions] == [DirichletUpdateA, DirichletUpdateB]

      assert opts[:learner_params][DirichletUpdateA] == %{
               prior_concentration: 0.5,
               learning_rate: 0.25,
               decay: 1.0
             }

      assert opts[:perceive_params] == %{n_iters: 3}

      {:ok, blanket} = SpecCompiler.blanket(spec)

      {:ok, pid} =
        Episode.start_link(
          [
            session_id: "sess-i187",
            maze: @maze,
            blanket: blanket,
            bundle: bundle,
            agent_id: "agent-i187",
            max_steps: 3,
            goal_idx: 5,
            mode: :pure
          ] ++ opts
        )

      assert {:ok, _} = Episode.step(pid)
      counts = :sys.get_state(pid).agent.state.bundle.dirichlet_a_counts
      # Seeded with 0.5 pseudo-counts per state plus learning_rate * q(s) mass.
      mass = counts |> List.flatten() |> Enum.sum()
      assert_in_delta mass, 0.5 * 9 + 0.25, 1.0e-3
      Episode.stop(pid)
    end
  end

  test "every enabled archetype compiles from its own seeded canvas" do
    for a <- Archetypes.enabled() do
      spec =
        Spec.new(%{
          id: "seed-#{a.id}",
          archetype_id: a.id,
          family_id: a.family_id,
          primary_equation_ids: a.primary_equation_ids,
          bundle_params: Map.merge(a.default_params, %{horizon: 2, policy_depth: 2}),
          topology: Archetypes.seed_topology(a)
        })

      assert {:ok, _, _} = SpecCompiler.compile(spec, Worlds.tiny_open_goal()), a.id
    end
  end
end
