defmodule WorkbenchWeb.Regressions.L5FeaturesRowTest do
  @moduledoc """
  `/guide/features` hard-coded that L5 runs two levels, while
  `WorldModels.Spec.TwoLevelRelease` promises that everything a learner reads about L5
  follows its setting. The row is now built from that setting: both settings are
  checked here, and the page shows the current one.
  """
  use WorkbenchWeb.ConnCase, async: true

  alias WorkbenchWeb.GuideLive.Features
  alias WorldModels.Spec.TwoLevelRelease

  defp l5_row(mode), do: Enum.find(Features.features(mode), &(&1.name == "Hierarchical (G5)"))

  defp escaped(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  test "the L5 row says what each setting runs" do
    two_level = l5_row(:two_level).note
    assert two_level =~ "Two-level planning runs as the L5 example in Labs and Studio"
    refute two_level =~ "design-only"

    design_only = l5_row(:design_only).note
    assert design_only =~ "The L5 example's upper block is design-only"
    assert design_only =~ "one flat agent"
    refute design_only =~ "Two-level planning runs"

    for note <- [two_level, design_only], do: assert(note =~ "AgentPlane.Hierarchical")

    # Only that row depends on the setting.
    assert Features.features(:two_level) -- [l5_row(:two_level)] ==
             Features.features(:design_only) -- [l5_row(:design_only)]
  end

  test "the page shows the row of the current setting", %{conn: conn} do
    assert Features.features() == Features.features(TwoLevelRelease.mode())
    other = if TwoLevelRelease.two_level?(), do: :design_only, else: :two_level

    {:ok, _view, html} = live(conn, "/guide/features")
    assert html =~ escaped(l5_row(TwoLevelRelease.mode()).note)
    refute html =~ escaped(l5_row(other).note)
  end
end
