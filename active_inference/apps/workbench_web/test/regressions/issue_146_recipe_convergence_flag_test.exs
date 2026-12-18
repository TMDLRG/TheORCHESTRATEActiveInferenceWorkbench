defmodule WorkbenchWeb.Regressions.Issue146RecipeConvergenceFlagTest do
  @moduledoc """
  #146 leftover: `perception-sweep-iteration-budget` said "the run reports how many
  [passes a mean-field sweep] used and flags a sweep that hit the limit". The flag
  (`inference_stamp`, `converged?`) lives only in the agent state, only on the
  mean-field path, and the recipe's run uses the exact path; no page shows it. The
  recipe now says what a learner sees.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.Perceive
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.EventLog.Setup
  alias WorldPlane.{ObservationEncoder, Worlds}

  @moduletag issue: 146

  @slug "perception-sweep-iteration-budget"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok
  end

  defp texts(recipe) do
    [recipe["runtime"]["expected_outcome"] | Map.values(recipe["audiences"])]
    |> Enum.join(" ")
  end

  test "the recipe no longer says the run reports the pass count or the flag" do
    text = texts(Loader.get(@slug))

    refute text =~ ~r/the run reports/i
    refute text =~ ~r/run (shows|reports|flags) .*pass/i
    assert text =~ "No page shows the pass count"
    assert text =~ "inference_stamp"
    assert text =~ "which this recipe runs"
  end

  test "what the run has to show: the exact path, and no stamp after Perceive" do
    {:ok, %{spec: spec, world: world}} = RecipeSpec.build(@slug)
    maze = Worlds.fetch(world)
    {:ok, bundle, _opts} = SpecCompiler.compile(spec, maze)

    assert bundle.inference_path == :marginal_message_passing

    blanket = SharedContracts.Blanket.maze_default()

    obs =
      ObservationEncoder.encode(
        %{maze: maze, pos: maze.start, t: 0, run_id: "r", terminal?: false},
        blanket
      )

    {agent, []} =
      ActiveInferenceAgent.cmd(
        ActiveInferenceAgent.fresh("a146", bundle, blanket),
        {Perceive, %{observation: obs}}
      )

    assert agent.state.t == 0
    assert agent.state.inference_stamp == nil
  end
end
