defmodule WorkbenchWeb.Regressions.GuideLinksTest do
  @moduledoc """
  Every in-app link on the guide's Labs and Jido pages must lead to a page.

  The Labs page linked seven `/learn/lab/*` routes that did not exist, and the
  knowledgebase's `06-runtime.md` style links resolved to `/guide/06-runtime.md`.
  """
  use WorkbenchWeb.ConnCase, async: true

  # The in-app paths a browser would request from `page`: relative links are
  # resolved against it, external and same-page links are left out.
  defp links(page) do
    {:ok, view, _html} = live(build_conn(), page)

    for [_, href] <- Regex.scan(~r/<a\s[^>]*?href="([^"]*)"/, render(view)),
        not String.starts_with?(href, ["#", "http://", "https://", "mailto:"]),
        uniq: true do
      URI.merge("http://app" <> page, href).path
    end
  end

  # A topic page answers 200 with "Topic not found", so look at the body too.
  defp broken?(path) do
    conn = get(build_conn(), path)
    conn.status != 200 or conn.resp_body =~ "Topic not found"
  rescue
    Phoenix.Router.NoRouteError -> true
  end

  test "the links on /guide/labs lead to pages" do
    paths = links("/guide/labs")

    assert Enum.count(paths, &String.starts_with?(&1, "/learninglabs/")) == 15
    assert Enum.filter(paths, &broken?/1) == []
  end

  # #47: the eight CBT modules were served but linked from no page of the app.
  test "every lab in learninglabs/ is linked from /guide/labs" do
    paths = links("/guide/labs")

    labs =
      Mix.Tasks.WorkbenchWeb.SyncLabs.source_dir()
      |> Path.join("*.html")
      |> Path.wildcard()
      |> Enum.map(&("/learninglabs/" <> Path.basename(&1)))

    assert length(labs) == 15
    assert labs -- paths == []

    # Their own "All labs" link must lead back to that page (it led to the /labs runner).
    for "/learninglabs/cbt_module_" <> _ = lab <- labs do
      html =
        File.read!(Path.join(Mix.Tasks.WorkbenchWeb.SyncLabs.source_dir(), Path.basename(lab)))

      assert html =~ ~s(href="/guide/labs"), "#{lab}: back link does not lead to /guide/labs"
    end
  end

  test "the links on /guide/jido and on its topic pages lead to pages" do
    paths = links("/guide/jido")
    topics = Enum.filter(paths, &(&1 =~ ~r{^/guide/jido/\d\d-}))

    assert length(topics) >= 26
    assert Enum.filter(paths, &broken?/1) == []

    for topic <- topics do
      assert {topic, Enum.filter(links(topic), &broken?/1)} == {topic, []}
    end
  end
end
