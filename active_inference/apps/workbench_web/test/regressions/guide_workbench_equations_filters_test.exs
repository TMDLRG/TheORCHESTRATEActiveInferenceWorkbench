defmodule WorkbenchWeb.Regressions.GuideWorkbenchEquationsFiltersTest do
  @moduledoc """
  `/guide/workbench` said the `/equations` page filters "by chapter,
  verification status, or family". It offers two filters, model type and model
  family. The guide now names the filters the page has, read off the page.
  """
  use WorkbenchWeb.ConnCase, async: true

  test "the guide names exactly the filters /equations offers" do
    {:ok, _view, equations} = live(build_conn(), "/equations")

    offered =
      for [_, what] <- Regex.scan(~r/<label[^>]*>\s*Filter by ([^<]+?)\s*<\/label>/, equations),
          do: what

    assert offered == ["model type", "model family"]

    {:ok, _view, guide} = live(build_conn(), "/guide/workbench")
    [_, card] = Regex.run(~r/<h2>\/equations -- the registry<\/h2>(.*?)<\/div>/s, guide)
    [_, claim] = Regex.run(~r/Filter by\s+(.*?)\./s, card)

    for what <- offered, do: assert(claim =~ what, "guide does not name the #{what} filter")
    refute claim =~ "chapter"
    refute claim =~ "status"
  end
end
