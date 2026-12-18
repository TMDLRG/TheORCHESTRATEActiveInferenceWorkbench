defmodule WorkbenchWeb.Regressions.MeadowSongClaimsTest do
  @moduledoc """
  The claim fence of `docs/decisions/bird-meadow-complex-resonant.md` (section 2.2,
  "Words"), in the texts a learner reads: the Bird Meadow page and the docs of the
  module that builds the Complex and Resonant birds.

  A bird here has a preference (a fixed list of numbers) and beliefs built into
  its model. Nothing in it runs low or is satisfied, so these texts do not say a
  bird calls, answers, replies, sings back, recognises, works out, learns, knows,
  decides, wants or needs anything, and do not say "its own song" or "whose
  song" for the song a partner sings.
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WorkbenchWeb.Endpoint

  # A function, not a module attribute: a compiled regex held in a module attribute does
  # not compile on Elixir 1.18 with OTP 28 (#78).
  defp forbidden do
    [
      ~r/\bcall(s|ed|ing)?\b/i,
      ~r/\banswer(s|ed|ing)?\b/i,
      ~r/\brepl(y|ies|ied|ying)\b/i,
      ~r/\b(sing|sings|sang|sung|singing) back\b/i,
      ~r/\bits own song\b/i,
      ~r/\bwhose song\b/i,
      ~r/\brecogni[sz]/i,
      ~r/\bwork(s|ed|ing)? out\b/i,
      ~r/\blearn(s|ed|ing|t)?\b/i,
      ~r/\bknow(s|n|ing)?\b/i,
      ~r/\bdecid(e|es|ed|ing)\b/i,
      ~r/\bwant(s|ed|ing)?\b/i,
      ~r/\bneed(s|ed|ing)?\b/i
    ]
  end

  # The two uses the packet itself requires: the belief "is given, not learned", and the
  # C3 sentence of its section 5, in which a belief puts probability "on the true answer"
  # (the right value, not something a bird does).
  @allowed ["given, not learned", "on the true answer"]

  defp offences(text) do
    cleaned = Enum.reduce(@allowed, text, &String.replace(&2, &1, ""))
    for pattern <- forbidden(), [hit | _] <- Regex.scan(pattern, cleaned), do: hit
  end

  defp squash(text), do: String.replace(text, ~r/\s+/, " ")

  test "the checker finds what it is for" do
    assert offences("The bird answers its partner.") == ["answers"]
    assert offences("It works out whose song it hears and sings back.") != []
    assert offences("The belief is given, not learned, and it is not accurate.") == []
    assert offences("It put probability 0.996, on average, on the true answer.") == []
    assert offences("The bird gives the true answer to its partner.") == ["answer"]
    assert offences("A bird sings more often right after hearing the song it prefers.") == []
  end

  test "the Bird Meadow page keeps to the fence, on both meadows" do
    {:ok, view, html} = live(build_conn(), "/labs/meadow")
    small = render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})

    for page <- [html, small] do
      doc = Floki.parse_document!(page)

      texts =
        for selector <- [
              ".meadow-tier-note",
              ".meadow-controls label",
              ".meadow-tagline",
              ".meadow-hint"
            ],
            node <- Floki.find(doc, selector),
            do: squash(Floki.text(node))

      assert length(texts) > 10

      for text <- texts do
        assert offences(text) == [], "#{inspect(offences(text))} in: #{text}"
      end
    end
  end

  test "the docs of the module that builds the two tiers keep to the fence" do
    {:docs_v1, _, _, _, %{"en" => moduledoc}, _, functions} =
      Code.fetch_docs(AgentPlane.BundleBuilder.MeadowSong)

    docs = [moduledoc | for({_, _, _, %{"en" => doc}, _} <- functions, do: doc)]
    assert length(docs) >= 5

    for doc <- docs do
      # Option and field names are code, not claims.
      prose = doc |> String.replace(~r/`[^`]*`/, "") |> squash()

      assert offences(prose) == [],
             "#{inspect(offences(prose))} in: #{String.slice(prose, 0, 200)}"
    end

    for required <- [
          "The tier names are labels kept from earlier versions, not descriptions.",
          "The belief is given, not learned, and it is not accurate",
          "Neither is a drive."
        ] do
      assert squash(moduledoc) =~ required
    end
  end
end
