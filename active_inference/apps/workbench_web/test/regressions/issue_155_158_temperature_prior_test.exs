defmodule WorkbenchWeb.Regressions.Issue158TemperatureTest do
  @moduledoc """
  #158 the Builder's plan temperature reached the engine inverted.
  #155 perception-only recipes ran from a prior that no observation can move.
  """
  use WorldModels.MnesiaCase, async: false

  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [155, 158]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    %{maze: Worlds.tiny_open_goal()}
  end

  # #158: the Builder's temperature was passed on as its inverse, so "lower = more
  # decisive" did the opposite. Checked on the posterior, not on the bundle key.
  test "#158 a lower plan temperature gives a more decided policy posterior", %{maze: maze} do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")

    [cold, mid, hot] =
      for t <- [0.05, 0.5, 10.0] do
        nodes =
          for n <- spec.topology.nodes do
            if n.type == "plan", do: %{n | params: %{"temperature" => t}}, else: n
          end

        spec = %{spec | topology: %{spec.topology | nodes: nodes}}
        {:ok, bundle, _} = SpecCompiler.compile(spec, maze)

        ActiveInferenceCore.DiscreteTime.policy_posterior(
          List.duplicate(0.0, 4),
          [0.0, 1.0, 2.0, 3.0],
          nil,
          temperature: bundle.softmax_temperature
        )
        |> Enum.max()
      end

    assert cold > mid
    assert mid > hot
  end

  test "#155 in every perception-only recipe the first belief can move" do
    for r <- WorkbenchWeb.Cookbook.Loader.list(), r["runtime"]["actions_used"] == ["perceive"] do
      {:ok, %{spec: spec, world: world}} = WorkbenchWeb.Cookbook.RecipeSpec.from_recipe(r)
      {:ok, bundle, _} = SpecCompiler.compile(spec, Worlds.fetch(world))
      assert {r["slug"], Enum.max(bundle.d) < 0.2} == {r["slug"], true}
    end
  end
end
