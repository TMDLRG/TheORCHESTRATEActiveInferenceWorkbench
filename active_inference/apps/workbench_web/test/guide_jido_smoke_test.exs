defmodule WorkbenchWeb.GuideJidoSmokeTest do
  @moduledoc "/guide/jido must render real knowledgebase content, not a 'not found' page (#138)."
  use WorkbenchWeb.ConnCase, async: true

  test "GET /guide/jido renders the MASTER-INDEX and the topic list", %{conn: conn} do
    {:ok, _view, html} = Phoenix.LiveViewTest.live(conn, "/guide/jido")
    refute html =~ "MASTER-INDEX.md not found"
    assert html =~ "Jido"
    assert html =~ "00-philosophy"
  end

  test "the heading counts the topic files the page lists", %{conn: conn} do
    {:ok, _view, html} = Phoenix.LiveViewTest.live(conn, "/guide/jido")

    n =
      WorkbenchWeb.KbPaths.knowledgebase_dir()
      |> File.ls!()
      |> Enum.count(&(String.ends_with?(&1, ".md") and &1 != "MASTER-INDEX.md"))

    assert html =~ "Curated knowledgebase (#{n} topics and the master index, 5700+ lines)"
  end
end
