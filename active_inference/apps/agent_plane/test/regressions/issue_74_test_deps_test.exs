defmodule AgentPlane.Regressions.Issue74TestDepsTest do
  @moduledoc """
  #74 — agent_plane's tests call `WorldPlane.Worlds` / `BirdMeadow`, but the app
  declared no `:world_plane` dependency, so `cd apps/agent_plane && mix test`
  failed with UndefinedFunctionError and only passed under the umbrella runner.
  The dependency must be declared, test-only (lib/ stays plane-separated).
  """
  use ExUnit.Case, async: true

  @moduletag issue: [74]

  @test_dir Path.expand("..", __DIR__)
  @mix Path.expand("../../mix.exs", __DIR__)

  test "tests that use WorldPlane are backed by a test-only :world_plane dependency" do
    users =
      for f <- Path.wildcard(Path.join(@test_dir, "**/*.exs")),
          Path.basename(f) != "plane_separation_test.exs",
          Path.basename(f) != Path.basename(__ENV__.file),
          File.read!(f) =~ ~r/\bWorldPlane\.[A-Z]/,
          do: Path.relative_to(f, @test_dir)

    assert users != [], "expected some tests to use WorldPlane (else this guard is vacuous)"

    assert File.read!(@mix) =~ ~r/\{:world_plane,[^}]*only:\s*:test/,
           "#{inspect(users)} use WorldPlane but mix.exs has no `only: :test` world_plane dep"
  end

  test "the test-only dependency makes the world modules loadable in this app's suite" do
    assert Code.ensure_loaded?(WorldPlane.Worlds)
    assert Code.ensure_loaded?(WorldPlane.Worlds.BirdMeadow)
  end
end
