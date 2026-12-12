defmodule WorkbenchWeb.Regressions.LabsServedCopiesTest do
  @moduledoc """
  The labs served by Phoenix (`priv/static/learninglabs`) are copies of the
  repo-root `learninglabs/*.html` made by `mix workbench_web.sync_labs`. After
  the lab math fixes (#30 #54 #62 #63 #160) the committed copies were stale, so
  the app kept serving the old, buggy labs. Every committed copy must equal its
  source.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [30, 54, 62, 63, 160]

  @src Mix.Tasks.WorkbenchWeb.SyncLabs.source_dir()
  @dest Path.expand("../../priv/static/learninglabs", __DIR__)

  test "every served lab copy is identical to learninglabs/ (run mix workbench_web.sync_labs)" do
    copies = Path.wildcard(Path.join(@dest, "*.html"))
    assert length(copies) >= 7

    norm = fn path -> path |> File.read!() |> String.replace("\r\n", "\n") end

    for copy <- copies do
      source = Path.join(@src, Path.basename(copy))
      assert File.exists?(source), "#{Path.basename(copy)} has no source"
      assert norm.(copy) == norm.(source), "#{Path.basename(copy)} is stale"
    end
  end
end
