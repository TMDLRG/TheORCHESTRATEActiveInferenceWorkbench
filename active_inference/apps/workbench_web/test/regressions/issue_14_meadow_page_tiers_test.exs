defmodule WorkbenchWeb.Regressions.Issue14MeadowPageTiersTest do
  @moduledoc """
  #14 page arm (`docs/decisions/audit-14-meadow-tiers.md`, gate T14c). Complex and
  Resonant birds ignore the preferred song (their hearing does not depend on anything the
  bird does), so the Meadow page offers Convergent and Simple only, and an event that
  asks for a removed tier changes nothing.
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 14

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "the page offers Convergent and Simple birds only, and says why" do
    {:ok, view, html} = live(build_conn(), "/labs/meadow")

    assert has_element?(view, "input[name=tier][value=convergent]")
    assert has_element?(view, "input[name=tier][value=simple]")
    refute has_element?(view, "input[name=tier][value=complex]")
    refute has_element?(view, "input[name=tier][value=resonant]")

    text = html |> Floki.parse_document!() |> Floki.text() |> String.replace(~r/\s+/, " ")
    assert text =~ "Complex and Resonant birds are no longer offered."
    assert text =~ "Singing changes nothing the bird's model predicts"
    assert text =~ "Simple birds now have 6 actions, not 9."
    refute text =~ "Each sings only the song it prefers"
  end

  test "a crafted select_tier event for a removed tier leaves the assigns unchanged" do
    {:ok, view, _} = live(build_conn(), "/labs/meadow")
    render_click(view, "select_tier", %{"tier" => "simple"})
    before = assigns(view) |> Map.drop([:flash, :__changed__])

    for tier <- ["complex", "resonant"] do
      render_click(view, "select_tier", %{"tier" => tier})
      assert Map.drop(assigns(view), [:flash, :__changed__]) == before, tier
    end

    # A bird placed next is a Simple bird.
    render_click(view, "place_bird", %{"col" => "1", "row" => "1"})
    assert [%{tier: :simple}] = assigns(view).placed
  end
end
