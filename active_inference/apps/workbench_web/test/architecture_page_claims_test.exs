defmodule WorkbenchWeb.ArchitecturePageClaimsTest do
  @moduledoc "The in-app architecture page must match the umbrella's real mix.exs deps (#135)."
  use ExUnit.Case, async: true

  @apps_dir Path.expand("../../", __DIR__)

  defp declared(app) do
    mix = File.read!(Path.join([@apps_dir, Atom.to_string(app), "mix.exs"]))

    # Test-only umbrella deps (`only: :test`, e.g. agent_plane's world_plane for its
    # own tests, #74) are not part of the architecture the page documents.
    ~r/\{:([a-z_]+),\s*in_umbrella:\s*true([^}]*)\}/
    |> Regex.scan(mix)
    |> Enum.reject(fn [_, _dep, opts] -> opts =~ ~r/only:\s*:test/ end)
    |> Enum.map(fn [_, dep, _opts] -> String.to_atom(dep) end)
    |> Enum.sort()
  end

  test "the page's umbrella dependency map equals the mix.exs declarations" do
    page = WorkbenchWeb.GuideLive.Technical.Architecture.umbrella_deps()

    actual =
      Map.new(File.ls!(@apps_dir), fn d -> {String.to_atom(d), declared(String.to_atom(d))} end)

    assert Map.new(page, fn {k, v} -> {k, Enum.sort(v)} end) == actual
  end

  test "the page names the real Runtime.act arity" do
    src =
      File.read!(
        Path.join(
          @apps_dir,
          "workbench_web/lib/workbench_web/live/guide_live/technical/architecture.ex"
        )
      )

    assert src =~ "Runtime.act/1"
    refute src =~ "Runtime.act/2"
    assert Code.ensure_loaded?(AgentPlane.Runtime)
    assert function_exported?(AgentPlane.Runtime, :act, 1)
    refute function_exported?(AgentPlane.Runtime, :act, 2)
  end
end
