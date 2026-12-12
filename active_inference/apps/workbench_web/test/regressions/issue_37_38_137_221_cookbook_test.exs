defmodule WorkbenchWeb.Regressions.Issue37Test do
  @moduledoc """
  #37  every Run path replaced the recipe by a seeded example: horizon, depth,
       preference, planner and learners on the card were display-only.
  #38  recipe links pointed at pages that do not exist and Run links dropped the
       recipe's world.
  #137 the recipe page ignored the learner path, and missing pages were a 200.
  #221 a recipe with malformed display fields passed the validator and crashed
       the cookbook.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Mix.Tasks.Cookbook.Validate
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec, Refs}
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorkbenchWeb.Qwen.PageContext
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [37, 38, 137, 221]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp compile(slug) do
    {:ok, %{spec: spec, world: world}} = RecipeSpec.register(slug)
    maze = Worlds.fetch(world)
    {:ok, bundle, opts} = SpecCompiler.compile(spec, maze)
    {spec, maze, bundle, SpecCompiler.episode_opts(opts)}
  end

  defp episode(slug) do
    {spec, maze, bundle, opts} = compile(slug)
    {:ok, blanket} = SpecCompiler.blanket(spec)

    {:ok, pid} =
      Episode.start_link(
        [
          maze: maze,
          blanket: blanket,
          bundle: bundle,
          agent_id: "agent-" <> slug,
          max_steps: 3,
          goal_idx: SpecCompiler.goal_idx(maze)
        ] ++ opts
      )

    pid
  end

  describe "#37 a recipe runs as printed on its card" do
    test "every runnable recipe compiles to its own settings" do
      runnable = Enum.filter(Loader.list(), &(RecipeSpec.runnable(&1) == :ok))
      assert length(runnable) == 42

      for r <- runnable do
        rt = r["runtime"]
        used = rt["actions_used"]
        {:ok, %{spec: spec, world: world}} = RecipeSpec.from_recipe(r)
        opts = SpecCompiler.episode_opts(elem(SpecCompiler.compile(spec, Worlds.fetch(world)), 2))

        assert {r["slug"], to_string(world)} == {r["slug"], rt["world"]}

        assert {r["slug"], spec.bundle_params.horizon, spec.bundle_params.policy_depth} ==
                 {r["slug"], rt["horizon"], rt["policy_depth"]}

        assert spec.bundle_params.preference_strength == rt["preference_strength"]

        planner =
          cond do
            "sophisticated_plan" in used -> :sophisticated
            "plan" in used -> :naive
            true -> :none
          end

        assert {r["slug"], opts[:planner_mode]} == {r["slug"], planner}

        learners = Enum.filter(used, &String.starts_with?(&1, "dirichlet"))
        assert {r["slug"], length(opts[:extra_actions])} == {r["slug"], length(learners)}
      end
    end

    test "the compiled model has the declared horizon and policies" do
      {_, _, bundle, _} = compile("planning-horizon-depth")
      assert bundle.horizon == 6
      assert hd(bundle.policies) |> length() == 4
    end

    test "a perception-only recipe updates beliefs and never acts" do
      pid = episode("perception-wall-signature-localisation")
      assert {:ok, entry} = Episode.step(pid)
      assert entry.action == nil
      assert length(entry.marginal_state_belief) > 1
      assert {:ok, _} = Episode.step(pid)
      assert Episode.inspect_state(pid).steps == 2
    end

    test "an A-learning recipe leaves B alone" do
      pid = episode("dirichlet-learn-a-matrix")
      before = :sys.get_state(pid).agent.state.bundle
      assert {:ok, _} = Episode.step(pid)
      assert {:ok, _} = Episode.step(pid)
      after_ = :sys.get_state(pid).agent.state.bundle
      refute after_.a == before.a
      assert after_.b == before.b
    end

    test "a recipe outside the loop is not offered a run" do
      assert {:error, why} = RecipeSpec.build("continuous-sinusoid-tracker")
      assert why =~ "continuous_step"

      {:ok, _v, html} = live(build_conn(), "/cookbook/continuous-sinusoid-tracker")
      assert html =~ "No run for this recipe"
      refute html =~ "/studio/run_recipe"

      {:ok, v, html} = live(build_conn(), "/labs?recipe=continuous-sinusoid-tracker")
      assert html =~ "cannot run in Labs"
      render_click(v, "create_episode", %{})
      assert Process.alive?(v.pid)

      assert get(build_conn(), "/studio/run_recipe", %{"recipe" => "continuous-sinusoid-tracker"}).status ==
               422
    end

    test "Labs, Studio and Builder open the recipe's own spec" do
      slug = "planning-horizon-depth"
      id = RecipeSpec.id(slug)

      {:ok, v, _} = live(build_conn(), "/labs?recipe=#{slug}")
      assert has_element?(v, "#labs-spec option[value='#{id}'][selected]")
      assert has_element?(v, "#labs-world option[value='corridor_turns'][selected]")

      {:ok, _v, html} = live(build_conn(), "/builder/new?recipe=#{slug}")
      assert html =~ id

      {:ok, v, _} = live(build_conn(), "/studio/new?recipe=#{slug}")
      assert has_element?(v, "#studio-world option[value='corridor_turns'][selected]")
    end
  end

  describe "#38 links" do
    test "every link of every recipe is a real page" do
      refs =
        for r <- Loader.list(),
            {_kind, list} <- Refs.for_recipe(r),
            %{path: path} when is_binary(path) <- list,
            uniq: true,
            do: path

      assert length(refs) > 30

      for path <- refs do
        case path do
          "/equations/" <> id ->
            assert ActiveInferenceCore.Equations.fetch(id)

          "/learn/session/" <> rest ->
            [ch, slug] = String.split(rest, "/")
            assert WorkbenchWeb.Book.Sessions.find(String.to_integer(ch), slug)

          file ->
            assert File.exists?(Application.app_dir(:workbench_web, "priv/static" <> file))
        end
      end
    end

    test "Qwen's recipe links use them and keep the world" do
      urls =
        PageContext.build(%{
          "page_type" => "cookbook_recipe",
          "page_key" => "planning-horizon-depth"
        })
        |> inspect(limit: :infinity, printable_limit: :infinity)

      assert urls =~ "world=corridor_turns"
      refute urls =~ "/equations/eq-"
    end
  end

  describe "#137 recipe page" do
    test "uses the learner's path" do
      conn = build_conn() |> Plug.Test.put_req_cookie("suite_path", "derivation")
      {:ok, v, _} = live(conn, "/cookbook/planning-horizon-depth")
      assert has_element?(v, "button[phx-value-path=derivation][aria-pressed=true]")
    end

    test "missing recipes and equations are 404s" do
      for path <- ["/cookbook/nope", "/equations/nope"] do
        {status, _, body} = assert_error_sent(404, fn -> get(build_conn(), path) end)
        assert status == 404
        assert body =~ "<"
      end
    end

    test "equations are marked for typesetting" do
      {:ok, v, _} = live(build_conn(), "/cookbook/planning-horizon-depth")
      assert has_element?(v, "#recipe-math[phx-hook=Math]")
    end
  end

  describe "#221 malformed display fields" do
    setup do
      %{recipe: Loader.get("planning-horizon-depth")}
    end

    test "the validator names them", %{recipe: r} do
      assert :ok = Validate.validate_recipe(r)

      for {key, bad} <- [
            {"title", %{"a" => 1}},
            {"tier_label", nil},
            {"minutes", %{}},
            {"tags", "notalist"},
            {"tags", [%{}]},
            {"audiences", %{"real" => %{}}},
            {"credits", "x"}
          ] do
        assert {:error, errs} = Validate.validate_recipe(Map.put(r, key, bad))
        assert Enum.any?(errs, &(&1 =~ key)), "#{key} accepted #{inspect(bad)}"
      end
    end

    test "a session that does not exist is rejected", %{recipe: r} do
      assert {:error, errs} = Validate.validate_recipe(Map.put(r, "session_refs", ["nope/s1"]))
      assert Enum.any?(errs, &(&1 =~ "does not exist"))
    end

    test "an override that does not fit fails the dry run", %{recipe: r} do
      bad = put_in(r, ["runtime", "c_preference_override"], [1.0, 2.0])
      assert {:error, _} = Validate.validate_recipe(bad)
    end
  end

  test "all shipped recipes validate" do
    for r <- Loader.list(),
        do: assert({r["slug"], :ok} == {r["slug"], Validate.validate_recipe(r)})
  end
end
