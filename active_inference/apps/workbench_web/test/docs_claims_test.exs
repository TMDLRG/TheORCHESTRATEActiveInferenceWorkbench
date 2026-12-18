defmodule WorkbenchWeb.DocsClaimsTest do
  @moduledoc "Docs that state facts derived from code are compared with the code (#79 #112 #159)."
  use ExUnit.Case, async: false

  alias WorkbenchWeb.Book.Sessions
  alias WorkbenchWeb.Docs.EventCatalog

  @web Path.expand("..", __DIR__)

  test "Sessions moduledoc states the real session count (#79)" do
    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(Sessions)
    assert doc =~ "#{Sessions.count()} sessions total"
  end

  # ---- README / OPS state what the code does (#337) -------------------------

  defp repo_doc(name),
    do: Path.expand("../../../#{name}", @web) |> File.read!() |> String.replace("\r\n", "\n")

  test "README states the real recipe counts (#337)" do
    recipes = WorkbenchWeb.Cookbook.Loader.list()
    runnable = Enum.count(recipes, &(WorkbenchWeb.Cookbook.RecipeSpec.runnable(&1) == :ok))
    readme = repo_doc("README.md")

    assert readme =~
             "#{length(recipes)}-recipe cookbook (#{runnable} runnable, #{length(recipes) - runnable} worked examples)"

    assert readme =~ "#{length(recipes)} recipes. #{runnable} are runnable"
    refute readme =~ "#{length(recipes)} runnable recipes"
  end

  test "README names the default inference path (#337)" do
    assert ActiveInferenceCore.DiscreteTime.inference_path() == :marginal_message_passing
    readme = repo_doc("README.md")
    assert readme =~ "with variational marginal message passing"
    refute readme =~ "with mean-field variational message passing"
  end

  test "README states the Labs mode and the learned-likelihood departure (#337)" do
    run = File.read!(Path.join(@web, "lib/workbench_web/live/labs_live/run.ex"))
    assert run =~ "get_env(:workbench_web, :labs_mode, :pure)"
    readme = repo_doc("README.md")
    refute readme =~ "boots a supervised episode"
    assert readme =~ "`mode: :pure` by default"

    # Inference really is the log of the mean: one column, counts 1 and 3.
    [[low], [high]] =
      ActiveInferenceCore.DiscreteTime.inference_log_a(%{
        learning_enabled: true,
        dirichlet_a_counts: [[1.0], [3.0]]
      })

    assert_in_delta low, :math.log(0.25), 1.0e-9
    assert_in_delta high, :math.log(0.75), 1.0e-9
    assert readme =~ "state inference uses `ln E[A]`"
  end

  test "OPS lists the compose services and the maze step budget (#337)" do
    ops = repo_doc("OPS.md")
    [_, block] = Regex.run(~r/^services:\n(.*?)(?=^\S|\z)/ms, repo_doc("docker-compose.yml"))
    services = Regex.scan(~r/^  ([a-z][\w-]*):$/m, block) |> Enum.map(&List.last/1)
    assert services == ["workbench"]
    assert ops =~ "defines one service, `workbench`"

    episode = File.read!(Path.join(@web, "lib/workbench_web/episode.ex"))
    [_, ms] = Regex.run(~r/:episode_step_budget_ms, ([\d_]+)\)/, episode)
    seconds = ms |> String.replace("_", "") |> String.to_integer() |> div(1000)
    assert ops =~ "a budget of #{seconds} s"
  end

  test "every Bus telemetry event is catalogued, and only DiscreteTime :stop is claimed (#112)" do
    names = EventCatalog.by_kind(:telemetry) |> Enum.map(& &1.name)
    assert Enum.any?(names, &(&1 == "[:active_inference_core, :discrete_time, :call, :stop]"))
    refute Enum.any?(names, &String.contains?(&1, "discrete_time, :call, :start"))
  end

  test "event-log names the catalog documents are emitted by the code (#112)" do
    lib = Path.expand("../../", @web)

    src =
      lib |> Path.join("**/lib/**/*.ex") |> Path.wildcard() |> Enum.map_join("\n", &File.read!/1)

    for %{kind: :event_log, name: name} <- EventCatalog.all() do
      assert src =~ ~s("#{name}"), "catalog documents #{name} but no code emits it"
    end

    refute EventCatalog.all() |> Enum.any?(&String.contains?(&1.payload, "best_policy_idx"))
  end

  test "guide pages no longer make the false claims from #159" do
    guide = Path.join(@web, "lib/workbench_web/live/guide_live")
    read = fn f -> File.read!(Path.join(guide, f)) end
    refute read.("learning.ex") =~ "Qwen-graded"
    refute read.("learning.ex") =~ "(localStorage)"
    refute read.("features.ex") =~ "Quizzes submit to Qwen"
    refute read.("voice.ex") =~ "{text, engine, voice_id}"
    refute read.("voice.ex") =~ "GET /speech/narrate"
    refute read.("studio.ex") =~ "hidden from the dashboard"
  end

  test "LevelUp lists the real learning-path ids and JidoDocs lists .livemd guides (#136)" do
    guide = Path.join(@web, "lib/workbench_web/live/guide_live")
    level_up = File.read!(Path.join(guide, "level_up.ex"))
    refute level_up =~ ~s(<code class="inline">story</code>)
    assert level_up =~ ~s(<code class="inline">kid</code>)
    assert File.read!(Path.join(guide, "jido_docs.ex")) =~ ".livemd"

    blocks = WorkbenchWeb.GuideLive.ExampleCatalog.all() |> Enum.flat_map(& &1.blocks)
    refute Enum.any?(blocks, &String.contains?(&1, "signal_broker"))
    refute Enum.any?(blocks, &String.contains?(&1, "composition_wire"))
  end

  test "KbPaths finds the knowledgebase and guides, and the boot guard is silent (#138)" do
    assert :ok = WorkbenchWeb.KbPaths.check()
    assert :ok = WorkbenchWeb.KbPaths.assert_available!()
  end

  test "KbPaths.check/0 reports what is missing and strict mode raises (#138)" do
    cwd = File.cwd!()
    tmp = Path.join(System.tmp_dir!(), "no_kb_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    try do
      File.cd!(tmp)
      # Resolution walks up from cwd, and tmp has no knowledgebase above it, but
      # __DIR__-independent candidates only look at cwd ancestors.
      case WorkbenchWeb.KbPaths.check() do
        {:error, missing} -> assert Enum.any?(missing, &String.contains?(&1, "MASTER-INDEX.md"))
        :ok -> flunk("expected a missing knowledgebase from #{tmp}")
      end

      System.put_env("WORKBENCH_STRICT_KB", "true")

      assert_raise RuntimeError, ~r/knowledgebase/, fn ->
        WorkbenchWeb.KbPaths.assert_available!()
      end
    after
      System.delete_env("WORKBENCH_STRICT_KB")
      File.cd!(cwd)
      File.rm_rf!(tmp)
    end
  end

  # ---- #176 / #177: operational + status claims are derived from code ----------

  @repo Path.expand("../../../..", __DIR__)

  defp doc(rel), do: File.read!(Path.join(@repo, rel))

  test "ComplexBird shapes quoted in OPS.md are the real ones (#177)" do
    # Building the 8x8 bundle takes ~20 s; its state count follows the same
    # n_pos * tokens * presence formula the builder uses.
    bundle =
      AgentPlane.BundleBuilder.Meadow.complex_position(width: 4, height: 4, preferred_token: :t1)

    assert bundle.dims.n_states == 160
    assert length(bundle.a) == bundle.dims.n_obs
    per_pos = div(bundle.dims.n_states, 16)
    assert 8 * 8 * per_pos == 640

    ops = doc("OPS.md")
    assert ops =~ "160-state"
    assert ops =~ "640-state"
    refute ops =~ "1152-state"
    refute ops =~ ~r/60\s?s(econd)? (per-action )?timeout/i
  end

  # The depth-2 4x4 ComplexBird tick that nx_benchmark_test.exs measures was quoted
  # as ~26 s, a figure taken with 81 policies before #141. Re-measured on 18 December
  # 2026 with today's policy count; the old figure survives only as a dated record.
  test "OPS quotes the benchmarked depth-2 ComplexBird tick as re-measured, with its policy count" do
    bundle =
      AgentPlane.BundleBuilder.Meadow.complex_position(
        width: 4,
        height: 4,
        preferred_token: :t1,
        policy_depth: 2
      )

    bench = doc("active_inference/apps/agent_plane/test/meadow/nx_benchmark_test.exs")
    assert bench =~ "complex_position(width: 4, height: 4, preferred_token: :t1, policy_depth: 2)"

    ops = doc("OPS.md")
    [row] = Regex.run(~r/^\| Earlier Complex, depth 2, 4×4 meadow .*$/m, ops)
    [_, figure] = Regex.run(~r/^\|[^|]*\|([^|]*)\|/, row)

    assert row =~ "#{bundle.dims.n_states} states, #{length(bundle.policies)} policies"
    assert figure =~ "18 December 2026"
    assert figure =~ "nx_benchmark_test.exs"
    refute figure =~ ~r/^\s*~26 s/

    # Every remaining mention of the old figure says when it was taken.
    for line <- String.split(ops, "\n"), line =~ ~r/\b26 s\b/ do
      assert line =~ "#141", "undated 26 s figure in OPS.md: #{String.slice(line, 0, 120)}"
    end

    refute ops =~ "takes tens of seconds per step"
    refute ops =~ "not with room to spare"
  end

  test "the documented Jido per-attempt timeout is the effective default (#177)" do
    exec =
      File.read!(Path.join(Mix.Project.deps_paths()[:jido_action], "lib/jido_action/exec.ex"))

    assert exec =~ "@default_timeout 30_000"
    assert doc("OPS.md") =~ "30 s default"
  end

  # #141: agent actions without their own timeout run in the calling process; OPS.md
  # must not say Meadow actions still get Jido's per-attempt timeout.
  # #26: the honesty manifest cited a test file by a path that did not resolve and
  # called tested work "scaffolded".
  test "every file the verification manifest cites as evidence exists (#26)" do
    umbrella = Path.join(@repo, "active_inference")

    paths =
      for entry <- WorkbenchWeb.Docs.VerificationManifest.all(),
          path <- Regex.scan(~r/[\w.\/{},-]+\.(?:exs|ex)\b/, entry.evidence) |> List.flatten(),
          expanded <- expand_braces(path),
          do: expanded

    assert length(paths) >= 10
    assert Enum.reject(paths, &File.exists?(Path.join(umbrella, &1))) == []

    dirichlet =
      Enum.find(WorkbenchWeb.Docs.VerificationManifest.all(), &(&1.id == "dirichlet-learning"))

    assert dirichlet.status == :verified
  end

  defp expand_braces(path) do
    case Regex.run(~r/^(.*)\{([^}]*)\}(.*)$/, path) do
      [_, pre, alts, post] -> for alt <- String.split(alts, ","), do: pre <> alt <> post
      nil -> [path]
    end
  end

  test "OPS.md says Meadow actions run in the calling process (#141)" do
    halt =
      File.read!(
        Path.join(@repo, "active_inference/apps/agent_plane/lib/agent_plane/halt_on_error.ex")
      )

    assert halt =~ "Keyword.put_new(opts || [], :timeout, 0)"

    ops = doc("OPS.md")
    assert ops =~ "runs each action in the calling process"
    refute ops =~ "so each action gets the Jido default of 30 s per attempt"
    # #337 #177: the capability table and the gate table said it too.
    refute ops =~ "Per-action 30s timeout"
    refute ops =~ "Within the 30 s Jido per-attempt timeout"
    assert ops =~ "no per-action timeout since #141"
  end

  test "the Nx benchmark asserts the Meadow page's step wait, not a 60 s Jido gate (#177)" do
    bench = doc("active_inference/apps/agent_plane/test/meadow/nx_benchmark_test.exs")
    refute bench =~ ~r/60\s?s Jido/
    refute bench =~ "us < 60_000_000"

    meadow = File.read!(Path.join(@web, "lib/workbench_web/live/meadow_live/index.ex"))
    [_, ms] = Regex.run(~r/MeadowEpisode\.step\(ep, ([\d_]+)\)/, meadow)
    assert bench =~ "@meadow_step_wait_ms #{ms}"
    assert bench =~ "assert us < @meadow_step_wait_ms * 1000"
  end

  test "DELIVERABLE.md counts match the code (#176)" do
    actions =
      Path.join(@repo, "active_inference/apps/agent_plane/lib/agent_plane/actions/*.ex")
      |> Path.wildcard()
      |> length()

    deliverable = doc("active_inference/DELIVERABLE.md")
    assert deliverable =~ "#{actions} action modules"
    assert deliverable =~ "#{length(WorldPlane.Worlds.all())} prebuilt worlds"
    assert deliverable =~ "#{length(ActiveInferenceCore.Equations.all())} records"
    refute deliverable =~ "4 prebuilt"
    refute deliverable =~ "38 tests"
  end

  test "README does not claim every agent is a real AgentServer or blanket 'Verified' (#176)" do
    readme = doc("README.md")
    refute readme =~ "Every agent is a real"
    assert readme =~ "mode: :pure"
    refute readme =~ "- **Verified**:"
    refute readme =~ "(verified / scaffolded / uncertain)"
  end

  test "README and the manifest say Studio runs a tracked AgentServer, not mode: :pure (#176)" do
    studio = File.read!(Path.join(@web, "lib/workbench_web/live/studio_live/new.ex"))
    assert studio =~ "Runtime.start_tracked_agent("
    assert studio =~ "Episode.attach("

    readme = doc("README.md")
    refute readme =~ "Labs/Studio/Meadow/Birdsong paths"
    assert readme =~ "Studio starts a tracked `Jido.AgentServer` for every run"

    entry =
      Enum.find(
        WorkbenchWeb.Docs.VerificationManifest.all(),
        &(&1.id == "jido-native-integration")
      )

    refute entry.notes =~ "Labs/Studio/Meadow"
    assert entry.notes =~ "Studio starts a tracked AgentServer for every run"
  end

  test "no code reads :nx_backend, and Math.Nx states the tolerances its test asserts (#79)" do
    core = Path.join(@repo, "active_inference/apps/active_inference_core")

    readers =
      Path.join(@repo, "active_inference/apps/*/lib/**/*.ex")
      |> Path.wildcard()
      |> Enum.filter(&(File.read!(&1) =~ ":nx_backend"))

    assert readers == []
    mix = File.read!(Path.join(core, "mix.exs"))
    refute mix =~ "Active when"
    assert mix =~ "No code reads a `:nx_backend` flag"

    test_src = File.read!(Path.join(core, "test/math_nx_test.exs"))
    [_, big] = Regex.run(~r/1000 x 1152".*?assert_in_delta p, n, ([\d.e-]+)/s, test_src)

    nx =
      Path.join(core, "lib/active_inference_core/math/nx.ex")
      |> File.read!()
      |> String.replace(~r/\s+/, " ")

    assert nx =~ "to within `#{big}` on the 1000 × 1152 matrix"
    refute nx =~ "within `1.0e-9` on random inputs at meadow scale (1000 × 1152)"
  end

  test "the #26 counts and claims are gone from the ReadmeAI files and the curriculum (#26)" do
    read = &File.read!(Path.join([@repo, "active_inference", &1]))

    refute read.("ReadmeAI.MD") =~ "38 tests"
    refute read.("ReadmeAI.MD") =~ "no end-to-end tests yet"
    refute read.("apps/workbench_web/ReadmeAI.MD") =~ "38-test"
    refute read.("apps/workbench_web/ReadmeAI.MD") =~ "not all end-to-end tested"
    refute read.("apps/active_inference_core/ReadmeAI.MD") =~ "~50 equations"

    # Setup creates five tables, and the event-log README says so.
    setup = read.("apps/world_models/lib/world_models/event_log/setup.ex")
    [_, tables] = Regex.run(~r/wait_for_tables!\(\[([^\]]+)\]\)/, setup)
    n = tables |> String.split(",") |> length()
    assert read.("apps/world_models/lib/world_models/event_log/ReadmeAI.MD") =~ "+ #{n} tables"

    # Per-app ReadmeAI files keep no test count (they went stale: 20, 5, 4, 8).
    for app <- ~w(active_inference_core agent_plane shared_contracts world_plane),
        file <- ["apps/#{app}/ReadmeAI.MD", "apps/#{app}/test/ReadmeAI.MD"] do
      refute read.(file) =~ ~r/\b\d+ tests\b/, file
    end

    # What learners read: the registry's count, not "every equation".
    texts = for s <- Sessions.all(), t <- Map.values(s.path_text), t =~ "/equations", do: t
    refute Enum.any?(texts, &(&1 =~ "Every equation in the text"))
    count = length(ActiveInferenceCore.Equations.all())
    assert Enum.any?(texts, &(&1 =~ "The #{count} equations the runtime and curriculum use"))

    hub = File.read!(Path.join(@web, "lib/workbench_web/live/learning_live/hub.ex"))
    refute hub =~ "Every equation from"
  end

  test "the voice guide names the speech routes the router has, all POST (#93)" do
    router = WorkbenchWeb.Router
    voice = File.read!(Path.join(@web, "lib/workbench_web/live/guide_live/voice.ex"))

    # Narration reads a chapter through the job API, one segment per job; the old
    # one-request chapter route is gone.
    for {path, doc} <- [
          {"/speech/speak", "POST /speech/speak"},
          {"/speech/submit", "POST /speech/submit"},
          {"/speech/audio/abc12345", "POST /speech/audio/:job_id"},
          {"/speech/stop/abc12345", "POST /speech/stop/:job_id"}
        ] do
      assert Phoenix.Router.route_info(router, "POST", path, "localhost") != :error, path
      assert Phoenix.Router.route_info(router, "GET", path, "localhost") == :error, path
      assert voice =~ doc
    end

    assert Phoenix.Router.route_info(router, "POST", "/speech/narrate/chapter/1", "localhost") ==
             :error

    refute voice =~ "/speech/narrate/chapter"
  end

  test "every document states the Jido knowledgebase's real topic count" do
    n =
      Path.join(@repo, "knowledgebase/jido")
      |> File.ls!()
      |> Enum.count(&(String.ends_with?(&1, ".md") and &1 != "MASTER-INDEX.md"))

    for file <- ["README.md", "RUN_LOCAL.md"] do
      assert doc(file) =~ "curated knowledgebase (#{n} topics)", file
      refute doc(file) =~ "curated knowledgebase (#{n + 1} topics)", file
    end

    assert doc("ARCHITECTURE.md") =~ "Jido framework reference (#{n} topic files)"

    assert File.read!(Path.join(@web, "lib/workbench_web/qwen/system_prompt.ex")) =~
             "#{n} curated topics"
  end

  test "the Studio guide gives the world contract's real callbacks" do
    all = WorldPlane.WorldBehaviour.behaviour_info(:callbacks)
    optional = WorldPlane.WorldBehaviour.behaviour_info(:optional_callbacks)
    required = all -- optional

    studio = File.read!(Path.join(@web, "lib/workbench_web/live/guide_live/studio.ex"))
    assert studio =~ "(#{length(required)} required callbacks:"
    refute studio =~ "8 callbacks"
    for {name, arity} <- required, do: assert(studio =~ "#{name}/#{arity}", "#{name}/#{arity}")

    # Episode drives a behaviour world only through the optional current_observation/1.
    assert {:current_observation, 1} in optional
    assert studio =~ "current_observation/1"

    assert doc("active_inference/apps/world_plane/lib/world_plane/world_behaviour.ex") =~
             "implement the #{length(required)} required callbacks"
  end

  test "OPS §7.2 reports no stale LiveView tests, and none is skipped or excluded" do
    ops = doc("OPS.md")
    refute ops =~ "Currently 4 such tests are stale"
    assert ops =~ "commit a1d594b"

    files =
      ["test/live/*.exs", "test/workbench_web/live/*.exs"]
      |> Enum.flat_map(&Path.wildcard(Path.join(@web, &1)))

    assert files != []

    for file <- files do
      refute File.read!(file) =~ ~r/@(module)?tag[ (]+:?(skip|flaky|slow_experiment)\b/, file
    end
  end

  test "the LibreChat agent map's doc names the content-keyed cache (#283)" do
    {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(WorkbenchWeb.LibreChatAgents)

    {_, _, _, %{"en" => all_doc}, _} =
      Enum.find(docs, &match?({{:function, :all, 0}, _, _, _, _}, &1))

    refute all_doc =~ "{mtime, size}"
    assert all_doc =~ "hash of the file's content"
  end

  # ---- #65 / #14: the L5 levels and the Meadow tiers ---------------------------

  # T65d (docs/decisions/audit-65-l5-relabel.md): no text may say the meta level's
  # POLICY sets the sub-agent's preference. That holds for both settings of
  # `WorldModels.Spec.TwoLevelRelease`: when the two levels run, what goes down is the
  # upper level's prediction of the next region, used as a preference, not its policy.
  # Functions, not module attributes, so the file compiles on Elixir 1.18 with OTP 28 (#78).
  defp coupling, do: ~r/polic(y|ies)\s+(posterior\s+)?(sets?|becomes?)\b[^.]{0,60}preference/i
  defp no_sector_model, do: ~r/no sector-level generative model/i

  test "no block, catalogue entry, recipe or port label claims a coupling that does not run (#65)" do
    alias WorldModels.Spec.{BlockSchema, Topology}

    blocks =
      for {type, s} <- BlockSchema.all(),
          do:
            {"block_schema #{type}",
             Enum.map_join([s | s.fields], " ", &(&1[:description] || ""))}

    node_types = for {type, t} <- Topology.node_types(), do: {"topology #{type}", t.description}

    catalogue =
      for e <- WorkbenchWeb.GuideLive.ExampleCatalog.all(),
          do:
            {"catalogue #{e.slug}",
             Enum.join([e.tagline, e.world_note, e.teaches | e.blocks], " ")}

    recipes =
      for r <- WorkbenchWeb.Cookbook.Loader.list(), do: {"recipe #{r["slug"]}", Jason.encode!(r)}

    for {where, text} <- blocks ++ node_types ++ catalogue ++ recipes do
      refute text =~ coupling(), where
      refute text =~ no_sector_model(), where
    end

    ports =
      for {type, t} <- Topology.node_types(),
          {dir, ports} <- t.ports,
          port <- Map.keys(ports),
          do: {type, dir, port, Topology.port_label(type, dir, port)}

    for {type, dir, port, label} <- ports do
      refute label =~ coupling(), "#{type} #{dir} #{port}"
    end

    if WorldModels.Spec.TwoLevelRelease.two_level?() do
      assert {"meta_agent", :out, "preference",
              "prediction of the next region (the lower level's preference)"} in ports

      assert {"sub_agent", :in, "preference",
              "preference for the next region (the upper level's prediction)"} in ports
    else
      assert {"meta_agent", :out, "preference", "preference (drawn, not executed)"} in ports
      assert {"sub_agent", :in, "preference", "preference (drawn, not executed)"} in ports
    end
  end

  test "OPS.md has the L5 note RUNTIME_GAPS.md points to, and no longer says the Meadow page builds Complex birds (#65, #14)" do
    assert doc("RUNTIME_GAPS.md") =~ "the L5 note in `OPS.md`"
    ops = doc("OPS.md")
    assert ops =~ "L5 hierarchical example"
    # The note describes both settings and names the one place that decides.
    assert ops =~ "`WorldModels.Spec.TwoLevelRelease`"
    assert ops =~ "design-only"
    assert ops =~ "`AgentPlane.Actions.HierarchicalPlan`"
    refute ops =~ "what the page builds"

    # The sector model is removed; no document may still offer it.
    for file <- ["OPS.md", "RUNTIME_GAPS.md", "README.md", "active_inference/README.md"] do
      refute doc(file) =~ "SectorModel", file
      refute doc(file) =~ "select_sector", file
    end
  end

  # ---- the two-level L5 agent: what it may be called ---------------------------

  # docs/decisions/l5-two-level-model.md, section 6 ("What learners see"): L5 is ONE
  # agent with a two-level model. No page, recipe or document may call its levels agents
  # or say they talk through signals, and none may call it a deep temporal model,
  # hierarchical inference, or say that the upper level infers. The fence sentences of
  # section 6 say exactly what it is not, in so many words; those are taken out before
  # the search.
  @fences [
    "This is not the deep temporal model of Friston et al. (2017)",
    "the upper level infers nothing of its own",
    "It is not a separate agent",
    "It is not a second agent",
    "no signal passes between them",
    "no signal passes between the levels"
  ]

  defp levels_as_agents,
    do: ~r/\b(meta|sub|upper|lower|two|both|second|separate)[- ]agents?\b|multi-agent/i

  defp banned do
    [
      {"calls the levels agents", levels_as_agents()},
      {"says the levels talk through signals", ~r/signals?\b/i},
      {"says \"deep temporal\"", ~r/deep temporal/i},
      {"says \"hierarchical inference\"", ~r/hierarchical inference/i},
      {"says \"the upper level infers\"", ~r/the upper level infers/i}
    ]
  end

  # The two-level texts are what learners see only while the release switch is at
  # :two_level; at :design_only these tests are skipped (and reported as skipped).
  @two_level_only if WorldModels.Spec.TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp fenced(text) do
    text = String.replace(text, ~r/\s+/, " ")
    Enum.reduce(@fences, text, &String.replace(&2, &1, ""))
  end

  # Everything a learner reads about L5, as {where, text}, under the current setting.
  defp l5_texts do
    alias WorldModels.Spec.{BlockSchema, Topology, TwoLevelRelease}

    blocks =
      for type <- ["meta_agent", "sub_agent"] do
        t = Topology.node_types()[type]

        labels =
          for {dir, ports} <- t.ports,
              port <- Map.keys(ports),
              do: Topology.port_label(type, dir, port)

        {"block #{type}",
         Enum.join(
           [BlockSchema.fetch(type).description, t.description, t[:label] || "" | labels],
           " "
         )}
      end

    entry = WorkbenchWeb.GuideLive.ExampleCatalog.fetch("l5-hierarchical-composition")

    catalogue =
      {"catalogue",
       Enum.join([entry.name, entry.tagline, entry.world_note, entry.teaches | entry.blocks], " ")}

    guide =
      doc("active_inference/apps/workbench_web/lib/workbench_web/live/guide_live/examples.ex")
      |> String.split("\n")
      |> Enum.filter(&(&1 =~ "L5" and &1 =~ "two_level?()" and not (&1 =~ "not WorldModels")))
      |> Enum.join(" ")

    manifest =
      WorkbenchWeb.Docs.VerificationManifest.all()
      |> Enum.find(&(&1.id == "hierarchical-composition"))

    # The part of the manifest note that is about L5 (the rest is about CompositionRuntime).
    l5_note =
      manifest.notes |> String.split(". ") |> Enum.filter(&(&1 =~ "L5")) |> Enum.join(". ")

    [
      catalogue,
      {"guide/examples", guide},
      {"Labs and Studio label", TwoLevelRelease.text(:run_label)},
      {"palette group", TwoLevelRelease.text(:palette_group)},
      {"verification note", l5_note}
      | blocks
    ]
  end

  test "the two-level texts are section 6's, word for word" do
    alias WorldModels.Spec.TwoLevelRelease

    assert TwoLevelRelease.text(:two_level, :upper_block) ==
             "The upper level of one agent's two-level model: regions of the maze. It is not a separate agent: it receives no observation and sends no action to the maze. Its belief over regions is the lower level's belief over tiles, summed by region. It scores plans over regions and passes down its prediction of the next region."

    assert TwoLevelRelease.text(:two_level, :lower_block) ==
             "The lower level of the same agent: tiles, walls and moves. This is the level that observes the maze and acts. Wired to the upper block, it takes the upper level's prediction of the next region as a preference, added to its preference for the goal. Unwired, it runs alone as one flat agent."

    for key <- [:upper_block, :lower_block] do
      assert TwoLevelRelease.text(:two_level, :"#{key}_schema") ==
               TwoLevelRelease.text(:two_level, key)
    end

    assert TwoLevelRelease.text(:two_level, :upper_name) == "upper level"
    assert TwoLevelRelease.text(:two_level, :lower_name) == "lower level"

    assert TwoLevelRelease.text(:two_level, :upper_out_port) ==
             "prediction of the next region (the lower level's preference)"

    assert TwoLevelRelease.text(:two_level, :lower_in_port) ==
             "preference for the next region (the upper level's prediction)"

    assert TwoLevelRelease.text(:two_level, :upper_in_port) ==
             "obs (not used: the upper level receives no observation)"

    assert TwoLevelRelease.text(:two_level, :palette_group) == "Two-level model"

    assert TwoLevelRelease.text(:two_level, :run_label) ==
             "Example — L5 Hierarchical (one agent, two levels)"

    # The result sentences: the pass sentence, the flat-agent sentence, the map.
    figures = %{h: 0.96, f0: 0.05, r: 0.2, fl: 0.99, fl1: 0.93}
    note = WorkbenchWeb.L5Result.world_note(figures)

    assert note =~
             "On the 11×11 maze, within 60 moves, 200 runs: one agent whose model has two levels."

    assert note =~
             "With the upper level, plans of 3 moves reached the goal in 96% of runs; without it, 5%; with a random next region, 20%."

    assert note =~
             "A flat agent that looks 30 moves ahead reached the goal in 93% of runs at the same temperature (today's example, at temperature 2: 99%). It reaches the goal too."

    assert String.ends_with?(note, "The region map is given, not learned.")
    # Before the experiment has run there are no figures, and none are made up.
    pending = WorkbenchWeb.L5Result.world_note(nil)
    assert pending =~ "has not been run yet"
    refute pending =~ "%"
    assert String.ends_with?(pending, "The region map is given, not learned.")
  end

  @tag skip: @two_level_only
  test "what learners see of L5 is section 6's: one agent, two levels" do
    texts = Map.new(l5_texts())
    catalogue = WorkbenchWeb.GuideLive.ExampleCatalog.fetch("l5-hierarchical-composition")

    assert catalogue.name == "Two-level agent"

    assert catalogue.tagline ==
             "One agent, two levels of one model: the region level's prediction becomes the tile level's preference."

    assert catalogue.teaches ==
             "Two-level planning by active inference inside one agent: an upper level of the model over regions, a lower one over tiles. The upper level's prediction of the next region is used as the lower level's preference. Both levels run in one Jido action of one agent; no signal passes between them."

    assert catalogue.world_note == WorkbenchWeb.L5Result.world_note()

    assert texts["guide/examples"] =~
             "<strong>L5 Two-level agent</strong> — one agent whose model has two levels; the region level's prediction sets the tile level's preference for the next region."

    assert texts["verification note"] ==
             "The L5 example is one agent with a two-level model; it does not use CompositionRuntime."

    assert texts["Labs and Studio label"] == "Example — L5 Hierarchical (one agent, two levels)"
  end

  @tag skip: @two_level_only
  test "nothing a learner reads calls L5's levels agents, says they talk through signals, or says more than section 6 allows" do
    module_docs =
      for module <- [AgentPlane.Actions.HierarchicalPlan, AgentPlane.BundleBuilder.TwoLevel] do
        {:docs_v1, _, _, _, %{"en" => text}, _, _} = Code.fetch_docs(module)
        {inspect(module), text}
      end

    # The L5 note of OPS.md, and every line of the READMEs and the gaps file that names L5.
    ops = doc("OPS.md")
    [_, rest] = String.split(ops, "### L5 hierarchical example", parts: 2)
    [note | _] = String.split(rest, "\n---", parts: 2)

    lines =
      for file <- ["README.md", "active_inference/README.md", "RUNTIME_GAPS.md"],
          line <- String.split(doc(file), "\n"),
          line =~ ~r/\bL5\b/,
          do: {"#{file}: #{String.slice(line, 0, 60)}", line}

    recipes =
      for r <- WorkbenchWeb.Cookbook.Loader.list(),
          r["slug"] =~ "hierarchical",
          do: {"recipe #{r["slug"]}", Jason.encode!(Map.drop(r, ["credits", "runtime"]))}

    everything = l5_texts() ++ module_docs ++ [{"OPS.md L5 note", note}] ++ lines

    for {where, text} <- everything, {what, pattern} <- banned() do
      refute fenced(text) =~ pattern,
             "#{where} #{what}: #{inspect(Regex.run(pattern, fenced(text)))}"
    end

    # The recipes are about the context-switch library, one agent too: they may not
    # call anything a second agent either.
    for {where, text} <- recipes do
      refute text =~ levels_as_agents(), where
      refute text =~ ~r/deep temporal|hierarchical inference|the upper level infers/i, where
    end

    # The fence sentences themselves are in the action's module doc.
    {_, action_doc} = hd(module_docs)
    flat = String.replace(action_doc, ~r/\s+/, " ")
    assert flat =~ "This is not the deep temporal model of Friston et al. (2017)"
    assert flat =~ "the upper level infers nothing of its own"

    assert flat =~
             "Here the only link downward is a preference and the only link upward is a sum."
  end

  # ---- how fast the voices are (measured 18 December 2026) -------------------

  defp flat(text), do: String.replace(text, ~r/\s+/, " ")

  defp voice_docs do
    guide = File.read!(Path.join(@web, "lib/workbench_web/live/guide_live/voice.ex"))

    [
      {"voice guide", flat(guide)},
      {"RUN_LOCAL.md", flat(repo_doc("RUN_LOCAL.md"))},
      {"OPS.md", flat(repo_doc("OPS.md"))}
    ]
  end

  test "the voice docs state the measured speeds with their date and machine, and what they mean" do
    for {where, text} <- voice_docs() do
      assert text =~ "18 December 2026", where
      assert text =~ ~r/CPU only, heavily loaded/, where
      # Piper: 964 characters, 57.8 s of speech in 3.12 s.
      assert text =~ "57.8 s", where
      assert text =~ "3.12 s", where
      # XTTS-v2: 997 characters, 67.5 s of speech in 609.5 s (9.0x), warm 17.3-19.3 s, cold 263 s.
      assert text =~ "609.5 s", where
      assert text =~ "9.0 times", where
      assert text =~ "17.3 to 19.3 s", where
      assert text =~ "263 s", where
      # What to do with it.
      assert text =~ ~r/Piper voice/, where
      assert text =~ ~r/short phrase/, where
      # Nothing is claimed about a GPU: the docs say it was not tried.
      assert text =~ ~r/(no|not).{0,12}GPU|GPU.{0,40}not tried|GPU was tried/, where
      refute text =~ ~r/GPU[^.]{0,40}\d+\s?x/, where
    end
  end

  test "the voice docs no longer say XTTS is for long-form narration or takes about 70 s" do
    guide = File.read!(Path.join(@web, "lib/workbench_web/live/guide_live/voice.ex"))
    features = File.read!(Path.join(@web, "lib/workbench_web/live/guide_live/features.ex"))

    for {where, text} <- [{"voice guide", guide}, {"features", features}] do
      refute text =~ "~70s", where
      refute text =~ "long-form narration", where
    end

    # The guide's table says XTTS is slower than real time and Piper faster.
    assert flat(guide) =~ "about 9x slower than real time on a CPU"
    assert flat(guide) =~ "about 20x faster than real time"
  end

  test "the speeds and limits the docs give are the voice service's" do
    jobs =
      Path.join(@repo, "ClaudeSpeak/claude-voice-connector-http/jobs.py")
      |> File.read!()
      |> String.replace("\r\n", "\n")

    num = fn name ->
      [_, n] = Regex.run(Regex.compile!(name <> ~S| = ([0-9.]+)|), jobs)
      n |> String.trim_trailing(".0")
    end

    assert jobs =~ ~s|DEFAULT_REALTIME_FACTOR = {"piper": 0.06, "xtts": 9.0}|
    assert num.("SLOW_FACTOR") == "0.8"
    min = num.("DEFAULT_SPEAK_TIMEOUT_MIN_S")
    max = num.("DEFAULT_SPEAK_TIMEOUT_MAX_S")

    for {where, text} <- voice_docs() do
      assert text =~ "VOICE_SPEAK_TIMEOUT_MIN_S", where
      assert text =~ "VOICE_SPEAK_TIMEOUT_MAX_S", where
      assert text =~ "(#{min})" or text =~ "(default #{min})", "#{where}: floor #{min}"
      assert text =~ "(#{max})" or text =~ "(default #{max})", "#{where}: ceiling #{max}"
      assert text =~ "realtime_factor", where
      assert text =~ "slow", where
    end

    # The service reads the variables the docs name, reports the fields the page reads,
    # and the compose file passes the variables to the voice container.
    assert jobs =~ ~s|"VOICE_SPEAK_TIMEOUT_MIN_S"|
    assert jobs =~ ~s|"VOICE_SPEAK_TIMEOUT_MAX_S"|
    assert jobs =~ ~s|"realtime_factor"|
    assert jobs =~ ~s|"slow"|
    compose = File.read!(Path.join(@repo, "Qwen3.6/compose.librechat-workshop.yml"))
    assert compose =~ "VOICE_SPEAK_TIMEOUT_MIN_S=${VOICE_SPEAK_TIMEOUT_MIN_S:-}"
    assert compose =~ "VOICE_SPEAK_TIMEOUT_MAX_S=${VOICE_SPEAK_TIMEOUT_MAX_S:-}"
  end

  test "the voice guide's 30 s for POST /speech/speak is the controller's wait" do
    controller = File.read!(Path.join(@web, "lib/workbench_web/speech_controller.ex"))
    assert controller =~ "@timeout_ms 30_000"

    for {where, text} <- voice_docs(), where != "OPS.md" do
      assert text =~ ~r/waits 30 s/, where
    end
  end
end
