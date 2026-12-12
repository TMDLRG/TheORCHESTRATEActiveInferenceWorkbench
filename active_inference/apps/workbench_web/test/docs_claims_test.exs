defmodule WorkbenchWeb.DocsClaimsTest do
  @moduledoc "Docs that state facts derived from code are compared with the code (#79 #112 #159)."
  use ExUnit.Case, async: true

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
end
