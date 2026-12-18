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
    bundle = AgentPlane.BundleBuilder.Meadow.complex(width: 4, height: 4, preferred_token: :t1)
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

  # ---- #65 / #14: the L5 levels and the Meadow tiers ---------------------------

  # T65d (docs/decisions/audit-65-l5-relabel.md): Labs and Studio run the L5 example as
  # one flat agent, so no text may say the meta level's policy sets the sub-agent's
  # preference, and the sector-level model (AgentPlane.SectorModel) exists as a library.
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

    assert {"meta_agent", :out, "preference", "preference (drawn, not executed)"} in ports
    assert {"sub_agent", :in, "preference", "preference (drawn, not executed)"} in ports
  end

  test "OPS.md has the L5 note RUNTIME_GAPS.md points to, and no longer says the Meadow page builds Complex birds (#65, #14)" do
    assert doc("RUNTIME_GAPS.md") =~ "the L5 note in `OPS.md`"
    ops = doc("OPS.md")
    assert ops =~ "L5 hierarchical example"
    assert ops =~ "`AgentPlane.SectorModel`"
    assert ops =~ "design-only"
    refute ops =~ "what the page builds"
  end
end
