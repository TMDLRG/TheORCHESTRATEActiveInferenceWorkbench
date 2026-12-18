defmodule WorkbenchWeb.Regressions.Issue14MeadowPageTiersTest do
  @moduledoc """
  Which bird tiers the Meadow page offers.

  #14 (`docs/decisions/audit-14-meadow-tiers.md`, gate T14c) took Complex and Resonant
  off the page because the preferred song made no difference to what they did. They
  were rebuilt in December 2026 (`docs/decisions/bird-meadow-complex-resonant.md`) and
  are offered again, each on one meadow: Complex on the 8x8, Resonant on the 4x4. An
  event that asks for a tier the meadow does not offer changes nothing.

  No test here starts a run with a Complex or Resonant bird.
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.MeadowLive.Index

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 14

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp text(html),
    do: html |> Floki.parse_document!() |> Floki.text() |> String.replace(~r/\s+/, " ")

  test "each meadow offers its own tiers" do
    assert Index.offered_tiers(:bird_meadow_8x8) == [:convergent, :simple, :complex]
    assert Index.offered_tiers(:bird_meadow_4x4) == [:convergent, :simple, :resonant]

    {:ok, view, _html} = live(build_conn(), "/labs/meadow")
    assert assigns(view).meadow_id == :bird_meadow_8x8

    assert has_element?(view, "input[name=tier][value=convergent]")
    assert has_element?(view, "input[name=tier][value=simple]")
    assert has_element?(view, "input[name=tier][value=complex]")
    refute has_element?(view, "input[name=tier][value=resonant]")

    render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})

    assert has_element?(view, "input[name=tier][value=convergent]")
    assert has_element?(view, "input[name=tier][value=simple]")
    assert has_element?(view, "input[name=tier][value=resonant]")
    refute has_element?(view, "input[name=tier][value=complex]")
  end

  test "the page says what each tier is, and what the run of December 2026 showed" do
    {:ok, _view, html} = live(build_conn(), "/labs/meadow")
    text = text(html)

    assert text =~ "The tier names are labels kept from earlier versions, not descriptions."
    assert text =~ "singing changes nothing the bird's model predicts"
    assert text =~ "Nothing in a bird runs low, fills up or is satisfied."
    assert text =~ "Each of these models has exactly one partner in it."
    assert text =~ "Complex and Resonant were rebuilt in December 2026."
    assert text =~ "A Complex bird is a Convergent bird with one more belief"
    assert text =~ "A Resonant bird is built with one fixed belief about its partner"
    assert text =~ "The belief is given, not learned, and it is not accurate"

    # The sentences of the packet's section 5, by first match for the run recorded in its
    # section 8.4, with that run's figures.
    assert text =~ "With a shared song, Complex birds stayed slightly closer (0.43 tiles)."
    assert text =~ "A shared song did not bring them a full tile closer."
    assert text =~ "this experiment does not compare them"
    assert text =~ "it is a check, not a finding"

    assert text =~
             "Measured: after a bird sang right after a song its partner sang next 50% of the time; after a bird sang into silence, 48%."

    assert text =~
             "Resonant birds sang more often right after hearing a song than after silence (49% against 17%)"

    assert text =~ "that part does not come from the preference"

    assert text =~
             "It is not evidence that the birds communicate, and nothing in them resonates."

    assert text =~ "docs/decisions/bird-meadow-complex-resonant.md (section 8)"
    refute text =~ "has not yet been tested over whole runs"
    assert text =~ "Simple birds now have 6 actions, not 9."
    refute text =~ "no longer offered"
    refute text =~ "Each sings only the song it prefers"
  end

  test "a crafted select_tier event for a tier the meadow does not offer changes nothing" do
    {:ok, view, _} = live(build_conn(), "/labs/meadow")
    render_click(view, "select_tier", %{"tier" => "simple"})
    before = assigns(view) |> Map.drop([:flash, :__changed__])

    for tier <- ["resonant", "complex_position", "resonant_swap", "nonsense"] do
      render_click(view, "select_tier", %{"tier" => tier})
      assert Map.drop(assigns(view), [:flash, :__changed__]) == before, tier
    end

    render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})
    render_click(view, "select_tier", %{"tier" => "complex"})
    assert assigns(view).tier == :simple

    # A bird placed next is a Simple bird.
    render_click(view, "place_bird", %{"col" => "1", "row" => "1"})
    assert [%{tier: :simple}] = assigns(view).placed
  end

  test "switching meadow drops birds of a tier the new meadow does not offer, and says so" do
    {:ok, view, _} = live(build_conn(), "/labs/meadow")
    render_click(view, "select_tier", %{"tier" => "complex"})
    assert assigns(view).tier == :complex
    render_click(view, "place_bird", %{"col" => "1", "row" => "1"})
    render_click(view, "select_tier", %{"tier" => "simple"})
    render_click(view, "place_bird", %{"col" => "2", "row" => "2"})
    render_click(view, "select_tier", %{"tier" => "complex"})
    assert [%{tier: :complex}, %{tier: :simple}] = assigns(view).placed

    html = render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})

    assert [%{tier: :simple, position: {2, 2}}] = assigns(view).placed
    assert assigns(view).tier == :convergent
    assert text(html) =~ "1 bird(s) of a tier this meadow does not offer were removed."

    # And back: a Resonant bird does not survive on the 8x8 meadow.
    render_click(view, "select_tier", %{"tier" => "resonant"})
    render_click(view, "place_bird", %{"col" => "0", "row" => "0"})
    render_click(view, "select_meadow", %{"id" => "bird_meadow_8x8"})
    assert [%{tier: :simple}] = assigns(view).placed
    assert assigns(view).tier == :convergent
  end

  test "the meadow cannot be changed while a run is going" do
    {:ok, view, _} = live(build_conn(), "/labs/meadow")
    render_click(view, "select_tier", %{"tier" => "simple"})
    render_click(view, "place_bird", %{"col" => "1", "row" => "1"})
    render_click(view, "start", %{})
    render_click(view, "pause", %{})

    render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})
    assert assigns(view).meadow_id == :bird_meadow_8x8
    assert [%{tier: :simple}] = assigns(view).placed

    render_click(view, "stop", %{})
  end

  test "Start builds each tier's bundle through build_bundle/2" do
    big = WorldPlane.Meadows.fetch(:bird_meadow_8x8)
    small = WorldPlane.Meadows.fetch(:bird_meadow_4x4)

    complex = Index.build_bundle(%{tier: :complex, preferred_token: :t2}, big)
    assert complex.dims.tier == :complex and complex.dims.n_states == 448
    assert complex.meadow_meta == %{tier: :complex, preferred_token: :t2, d_max: big.d_max}

    resonant = Index.build_bundle(%{tier: :resonant, preferred_token: :t2}, small)
    assert resonant.dims.tier == :resonant and resonant.dims.n_states == 288
    assert resonant.meadow_meta.d_max == small.d_max
    assert resonant.meadow_meta.p_answer == 0.5 and resonant.meadow_meta.answer_needs_song
    refute Map.has_key?(resonant, :resonant_meta)
  end
end
