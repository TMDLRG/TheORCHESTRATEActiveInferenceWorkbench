defmodule WorkbenchWeb.Regressions.Issue29BundleIdTest do
  @moduledoc """
  #29 item 13 -- `SpecCompiler.compile/3` claimed sameness, but `bundle_id` is a
  random instance id. The documented contract is now: everything except
  `:bundle_id` is reproducible, and that id is unique per build.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [29]

  alias SharedContracts.Blanket
  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldPlane.Worlds

  test "two compiles agree on everything but the per-build bundle_id" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
    maze = Worlds.tiny_open_goal()
    opts = [blanket: Blanket.maze_default()]

    {:ok, b1, o1} = SpecCompiler.compile(spec, maze, opts)
    {:ok, b2, o2} = SpecCompiler.compile(spec, maze, opts)

    assert b1.bundle_id != b2.bundle_id
    assert Map.delete(b1, :bundle_id) == Map.delete(b2, :bundle_id)
    assert o1 == o2

    doc = Code.fetch_docs(SpecCompiler) |> elem(4) |> Map.fetch!("en")
    assert doc =~ "bundle_id"
    refute doc =~ "**Pure**"
  end

  test "goal_idx is derived from the maze goal, not n_states - 1 (#29 item 2)" do
    maze = Worlds.tiny_open_goal()
    {c, r} = maze.goal
    assert SpecCompiler.goal_idx(maze) == r * maze.width + c
    refute SpecCompiler.goal_idx(maze) == maze.width * maze.height - 1
  end
end
