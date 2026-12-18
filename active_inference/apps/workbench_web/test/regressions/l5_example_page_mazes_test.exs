defmodule WorkbenchWeb.Regressions.L5ExamplePageMazesTest do
  @moduledoc """
  An example's page offers a run only in the mazes its spec compiles for.

  The page listed every maze under "Run this agent", with the words "the SpecCompiler
  will adapt the bundle to the world you choose". The two-level L5 example is refused in
  the cue maze (a maze with a hidden context), so that button led to "Compile failed".
  The page now leaves that maze out for a two-level spec and says why, by the compiler's
  own rule and in its own words. Nothing here runs an agent.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{SpecCompiler, SpecErrors}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds
  alias WorldModels.Spec.TwoLevelRelease
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @l5 "example-l5-hierarchical-composition"
  @l1 "example-l1-hello-pomdp"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp run_link(spec_id, maze), do: "/labs/run?spec_id=#{spec_id}&amp;world_id=#{maze}"

  defp page(slug) do
    {:ok, _view, html} = live(build_conn(), "/guide/examples/#{slug}")
    html
  end

  test "every maze the L5 page offers is one its spec compiles for" do
    html = page("l5-hierarchical-composition")
    spec = Seeds.Examples.fetch(@l5)

    for maze <- Worlds.all() do
      offered? = html =~ run_link(@l5, maze.id)
      compiles? = match?({:ok, _, _}, SpecCompiler.compile(spec, maze))

      assert offered? == compiles?,
             "#{maze.id}: offered on the page: #{offered?}; compiles: #{compiles?}"
    end
  end

  test "the L5 page says which maze it leaves out, and why, while L5 runs two levels" do
    html = page("l5-hierarchical-composition")
    reason = SpecErrors.text({:two_level_unsupported, :cue_maze})

    if TwoLevelRelease.two_level?() do
      refute html =~ run_link(@l5, :cue_t_maze)
      assert html =~ "Not offered: cue_t_maze."
      assert html =~ Phoenix.HTML.html_escape(reason) |> Phoenix.HTML.safe_to_string()
    else
      assert html =~ run_link(@l5, :cue_t_maze)
      refute html =~ "Not offered:"
    end
  end

  test "a flat example's page still offers every maze" do
    html = page("l1-hello-pomdp")

    for maze <- Worlds.all(), do: assert(html =~ run_link(@l1, maze.id), "#{maze.id}")
    refute html =~ "Not offered:"
  end
end
