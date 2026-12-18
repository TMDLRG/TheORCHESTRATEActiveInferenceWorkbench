defmodule WorkbenchWeb.Regressions.RecipeClaimsTest do
  @moduledoc """
  #155 one-hot D froze the first observation; the uniform-D option was ignored.
  #156 a recipe taught forward-backward smoothing the sweep does not do.
  #157 SophisticatedPlan recipes taught recursive search / commit-k.
  #158 temperature / C-override / decay / EFE-column / C representation claims.
  #234 unknown slugs and bad overrides must not run silently.
  """
  use WorldModels.MnesiaCase, async: false

  alias ActiveInferenceCore.{DiscreteTime, Math}
  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{Perceive, Plan}
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.EventLog.Setup
  alias WorldPlane.{ObservationEncoder, Worlds}

  @moduletag issue: [155, 156, 157, 158, 234]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok
  end

  defp compile(recipe) do
    {:ok, %{spec: spec, world: world}} = RecipeSpec.from_recipe(recipe)
    maze = Worlds.fetch(world)
    {:ok, bundle, _opts} = SpecCompiler.compile(spec, maze)
    {bundle, maze}
  end

  defp first_belief(bundle, maze) do
    blanket = SharedContracts.Blanket.maze_default()

    obs =
      ObservationEncoder.encode(
        %{maze: maze, pos: maze.start, t: 0, run_id: "r", terminal?: false},
        blanket
      )

    agent = ActiveInferenceAgent.fresh("a", bundle, blanket)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    a1.state.marginal_state_belief
  end

  describe "#155 uniform prior" do
    for slug <- ~w(bayes-one-step-coin perception-wall-signature-localisation
                   perception-sweep-iteration-budget multimodal-silence-informs
                   epistemic-uniform-prior-blind-spot) do
      test "#{slug}: D is uniform and the first observation moves the belief" do
        recipe = Loader.get(unquote(slug))
        assert recipe["runtime"]["d_prior"] == "uniform"
        {bundle, maze} = compile(recipe)
        n = bundle.dims.n_states

        assert_in_delta Math.entropy(bundle.d), :math.log(n), 1.0e-9
        belief = first_belief(bundle, maze)
        assert Math.entropy(belief) < Math.entropy(bundle.d) - 1.0e-3
      end
    end

    test "control: with the default point-mass D no observation can move the belief" do
      recipe = Loader.get("planning-horizon-depth")
      refute Map.has_key?(recipe["runtime"], "d_prior")
      {bundle, _maze} = compile(recipe)
      assert Math.entropy(bundle.d) == 0.0
    end

    test "BundleBuilder validates :d_prior" do
      assert_raise ArgumentError, ~r/d_prior/, fn ->
        AgentPlane.BundleBuilder.for_maze(
          width: 3,
          height: 1,
          start_idx: 0,
          goal_idx: 2,
          blanket: SharedContracts.Blanket.maze_default(),
          d_prior: :bogus
        )
      end
    end

    test "the loader rejects an unknown d_prior" do
      bad = put_in(Loader.get("bayes-one-step-coin"), ["runtime", "d_prior"], "peaky")
      assert {:error, msg} = Loader.runtime_opts(bad)
      assert msg =~ "d_prior"
    end
  end

  describe "#158 temperature" do
    test "softmax_beta reaches the compiled bundle (the engine divides by T = 1/beta)" do
      recipe = Loader.get("planning-softmax-temperature")
      assert recipe["runtime"]["softmax_beta"] == 2.0
      {bundle, _} = compile(recipe)
      assert_in_delta bundle.softmax_temperature, 0.5, 1.0e-9

      {b4, _} = compile(put_in(recipe, ["runtime", "softmax_beta"], 4.0))
      assert_in_delta b4.softmax_temperature, 0.25, 1.0e-9
    end

    test "a non-positive beta is rejected" do
      bad = put_in(Loader.get("planning-softmax-temperature"), ["runtime", "softmax_beta"], 0)
      assert {:error, msg} = Loader.runtime_opts(bad)
      assert msg =~ "softmax_beta"
    end

    test "the recipe teaches the engine's posterior sigma((ln E - F - gamma G) / T), with F" do
      recipe = Loader.get("planning-softmax-temperature")
      assert recipe["math"]["latex"] =~ "F(\\pi)"
      assert recipe["math"]["symbols"]["F(pi)"] =~ "cancels"
      assert recipe["audiences"]["real"] =~ "ln E - F - gamma G"
      assert Loader.claim_errors(recipe) == []
    end

    test "what the recipe says about F holds: equal across policies on the default path only" do
      {bundle, maze} = compile(Loader.get("planning-softmax-temperature"))
      assert bundle.inference_path == :marginal_message_passing

      f_after_plan = fn bundle ->
        blanket = SharedContracts.Blanket.maze_default()

        obs =
          ObservationEncoder.encode(
            %{maze: maze, pos: maze.start, t: 0, run_id: "r", terminal?: false},
            blanket
          )

        agent = ActiveInferenceAgent.fresh("a", bundle, blanket)
        {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
        {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
        a2.state.last_f
      end

      [f0 | rest] = f_after_plan.(bundle)
      assert rest != [] and Enum.all?(rest, &(abs(&1 - f0) < 1.0e-9))

      mean_field = f_after_plan.(%{bundle | inference_path: :mean_field_vmp})
      assert Enum.max(mean_field) - Enum.min(mean_field) > 1.0e-6
    end
  end

  describe "#66 noisy cue reliability" do
    test "the conflicting-cues recipe's cue_reliability reaches A: a wrong cue is less likely, not impossible" do
      recipe = Loader.get("multimodal-conflicting-cues")
      assert recipe["runtime"]["cue_reliability"] == 0.75
      {bundle, maze} = compile(recipe)
      # The tile left of the goal: its true cue is east.
      s = 1 * maze.width + 1
      slots = AgentPlane.ObsAdapter.cue_slots()

      by_cue =
        for o <- 0..(bundle.dims.n_obs - 1), reduce: %{} do
          acc ->
            slot = Enum.at(slots, div(rem(o, 10), 2))

            Map.update(
              acc,
              slot,
              bundle.a |> Enum.at(o) |> Enum.at(s),
              &(&1 + (bundle.a |> Enum.at(o) |> Enum.at(s)))
            )
        end

      assert_in_delta by_cue[:east], 0.75, 1.0e-6
      assert_in_delta by_cue[:west], 0.25 / 4, 1.0e-6
    end

    test "an out-of-range cue_reliability is rejected" do
      for bad <- [0.1, 1.0, "x"] do
        recipe =
          put_in(Loader.get("multimodal-conflicting-cues"), ["runtime", "cue_reliability"], bad)

        assert {:error, msg} = Loader.runtime_opts(recipe)
        assert msg =~ "cue_reliability"
      end
    end
  end

  describe "#158 Dirichlet decay" do
    test "the forgetting recipe's decay reaches both learner blocks" do
      recipe = Loader.get("dirichlet-forget-then-relearn")
      assert recipe["runtime"]["dirichlet_decay"] == 0.9
      {:ok, %{spec: spec}} = RecipeSpec.from_recipe(recipe)

      decays =
        for n <- spec.topology.nodes,
            n.type in ["dirichlet_a_learner", "dirichlet_b_learner"],
            do: n.params["decay"]

      assert decays == [0.9, 0.9] or decays == [0.9]
      assert length(decays) >= 1
    end

    test "an out-of-range decay is rejected by the loader" do
      for bad <- [0, 1.5, "x"] do
        recipe =
          put_in(Loader.get("dirichlet-forget-then-relearn"), ["runtime", "dirichlet_decay"], bad)

        assert {:error, msg} = Loader.runtime_opts(recipe)
        assert msg =~ "dirichlet_decay"
      end
    end
  end

  describe "#156 #157 #158 teaching text matches the runtime" do
    test "no shipped recipe claims smoothing, recursion, commit-k or softmax(C)" do
      for r <- Loader.list() do
        assert Loader.claim_errors(r) == [], "#{r["slug"]}: #{inspect(Loader.claim_errors(r))}"
      end
    end

    test "the validator catches each retired claim" do
      claims = [
        "is a forward-backward smoother",
        "Smoothing-vs-filtering tutor using the bundle's forward-backward sweep.",
        "run the forward backward pass",
        "recursive lookahead",
        "run SophisticatedPlan with commit in {1, 2, 3}",
        "C = softmax(logits)",
        "epistemic (info-gain) and pragmatic (preference) columns",
        # #158: the retired softmax-temperature formula, without F
        "q(\\pi) = \\sigma_\\beta(-G(\\pi))",
        "\\frac{\\exp(-\\beta \\, G(\\pi))}{Z}",
        "q(pi) = exp(-beta G) / Z"
      ]

      for c <- claims do
        assert Loader.claim_errors(%{"audiences" => %{"real" => c}}) != [], c
      end
    end

    test "the filtering recipe may say what it is not" do
      assert Loader.claim_errors(%{"x" => "this is not forward-backward smoothing"}) == []
      assert Loader.get("perception-belief-over-history")["orchestrate"]["role"] =~ "Filtering"
    end

    test "the tutors' prompts and the guide make no retired claim either" do
      repo = Path.expand("../../../../..", __DIR__)

      texts =
        Path.wildcard("#{repo}/tools/librechat_seed/*.yaml") ++
          Path.wildcard("#{repo}/tools/librechat_seed/*.md") ++
          Path.wildcard("#{repo}/active_inference/labs/*.md") ++
          Path.wildcard("#{repo}/active_inference/apps/workbench_web/lib/**/guide_live/**/*.ex")

      assert length(texts) > 20

      for path <- texts do
        assert Loader.claim_errors(%{"text" => File.read!(path)}) == [], path
      end
    end

    test "the runtime does what the filtering recipe says: the past counts through the prior" do
      {bundle, maze} = compile(Loader.get("perception-belief-over-history"))
      blanket = SharedContracts.Blanket.maze_default()
      n = bundle.dims.n_states
      # Broad enough that one observation does not settle where the agent is.
      bundle = %{bundle | d: List.duplicate(1 / n, n)}

      packet = fn pos ->
        world = %{maze: maze, pos: pos, t: 0, run_id: "r", terminal?: false}
        ObservationEncoder.encode(world, blanket)
      end

      [p1, p2, p3 | _] = for {pos, tile} <- Enum.sort(maze.grid), tile != :wall, do: pos

      # With the same prior, earlier observations are not used again ...
      beliefs = fn positions ->
        history = Enum.map(positions, &AgentPlane.ObsAdapter.to_obs_vector(packet.(&1)))
        DiscreteTime.choose_action(bundle, DiscreteTime.fresh_beliefs(bundle), history, 2).beliefs
      end

      assert beliefs.([p3]) == beliefs.([p1, p2, p3])

      # ... but an agent that lived through them carries them in its prior.
      after_both = fn first ->
        agent = ActiveInferenceAgent.fresh("a", bundle, blanket)
        ticks = for pos <- [first, p3], do: {Perceive, %{observation: packet.(pos)}}
        {agent, []} = ActiveInferenceAgent.cmd(agent, ticks)
        agent.state.marginal_state_belief
      end

      refute after_both.(p1) == after_both.(p2)
    end

    test "sophisticated-plan recipes describe what SophisticatedPlan returns" do
      for slug <-
            ~w(sophisticated-plan-tree-search sophisticated-plan-partial-observability
                     sophisticated-plan-commitment sophisticated-plan-prune sophisticated-plan-vs-naive) do
        r = Loader.get(slug)
        text = r |> Map.take(["audiences", "runtime"]) |> inspect()

        assert text =~
                 ~r/not implemented|does not|not available|no commit|no setting|not guaranteed|heuristic/i,
               "#{slug} should state the limit"
      end
    end
  end

  describe "#156 the recipe's page" do
    import Phoenix.ConnTest
    import Phoenix.LiveViewTest

    @endpoint WorkbenchWeb.Endpoint

    test "does not say forward-backward, except that it is not" do
      {:ok, _view, html} =
        live(build_conn(), "/cookbook/perception-belief-over-history")

      assert html =~ "Filtering, Not Smoothing"
      assert html =~ "not forward-backward smoothing"
      refute html =~ ~r/(?<!not )forward[- ]backward/i
    end
  end

  describe "#234 unknown slugs and bad overrides" do
    test "an unknown slug is an error, never a silent L1 run" do
      assert {:error, _} = RecipeSpec.build("no-such-recipe")
      assert {:error, _} = Loader.spec_for("no-such-recipe")
      refute function_exported?(Loader, :spec_id_for, 1)
    end

    test "malformed C / precision overrides fail the loader and the dry run" do
      base = Loader.get("preference-sculpt-trajectory")

      for key <- ["c_preference_override", "precision_vector"],
          bad <- [[1.0], ["a"], "text"] do
        recipe = put_in(base, ["runtime", key], bad)
        assert {:error, _} = Loader.runtime_opts(recipe)
        assert {:error, _} = RecipeSpec.from_recipe(recipe)
      end
    end

    test "the compiled goal is the maze's goal tile" do
      maze = Worlds.fetch(:tiny_open_goal)
      {gc, gr} = maze.goal
      assert SpecCompiler.goal_idx(maze) == gr * maze.width + gc
    end
  end
end
