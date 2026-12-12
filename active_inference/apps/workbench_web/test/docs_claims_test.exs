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
end
