defmodule WorkbenchWeb.Regressions.Issue111Test do
  @moduledoc "#111: PolicyVisual fabricated a winner/trajectory before any plan, hid non-cardinal mass and lost revisits."
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.Components.PolicyVisual
  alias WorldPlane.Worlds

  @moduletag issue: [111]

  defp bars(summary), do: render_component(&PolicyVisual.policy_bars/1, summary: summary)

  defp overlay(summary),
    do:
      render_component(&PolicyVisual.trajectory_overlay/1,
        summary: summary,
        maze: Worlds.tiny_open_goal()
      )

  test "no plan yet: no winner and no bars" do
    html = bars(%{agent: %{policies: [], policy_posterior: []}})
    refute html =~ ~s(class="policy-bar winner)
    refute html =~ ~s(class="bar-fill")
    assert html =~ "No plan yet"
  end

  test "non-cardinal policies keep their mass" do
    html =
      bars(%{
        agent: %{policies: [[:stay], [:sing_a], [:listen]], policy_posterior: [0.2, 0.5, 0.3]}
      })

    assert html =~ "sing_a"
    assert html =~ "0.500"
    assert html =~ ~r/class="policy-bar winner"[^>]*>\s*<div class="label">[^<]*sing_a/
  end

  test "no trajectory is drawn before a policy was planned" do
    world = Worlds.tiny_open_goal()

    html =
      overlay(%{
        agent: %{
          best_policy_actions: List.duplicate(:move_north, 6),
          last_action: nil,
          policy_posterior: []
        },
        world: %{pos: world.start}
      })

    refute html =~ "Predicted trajectory"
  end

  test "revisited tiles show every visit" do
    world = Worlds.tiny_open_goal()

    html =
      overlay(%{
        agent: %{
          best_policy_actions: [:move_east, :move_west, :move_east],
          last_action: :move_east,
          policy_posterior: [1.0]
        },
        world: %{pos: world.start}
      })

    assert html =~ "1,3"
  end
end
