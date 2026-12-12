defmodule WorkbenchWeb.Regressions.Issue76FiguresTest do
  @moduledoc """
  #76: the extractor shipped the page of the first *mention* of each figure as
  an uncropped 900x1350 full-page scan (header, body text, watermark).
  `priv/static/book/figures/manifest.json` records what was cut; this test
  checks the shipped PNGs against it without needing the (gitignored) PDF.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [76]

  alias WorkbenchWeb.Book.{Chapters, Sessions}

  @dir Path.expand("../../priv/static/book/figures", __DIR__)
  @manifest @dir |> Path.join("manifest.json") |> File.read!() |> Jason.decode!()

  defp png_size(path) do
    <<137, 80, 78, 71, 13, 10, 26, 10, _len::32, "IHDR", w::32, h::32, _::binary>> =
      File.read!(path)

    {w, h}
  end

  test "every referenced figure has an asset, a manifest entry and a caption" do
    referenced =
      (Enum.flat_map(Chapters.all(), & &1.figures) ++ Enum.flat_map(Sessions.all(), & &1.figures))
      |> Enum.uniq()

    for fig <- referenced do
      entry = @manifest[fig]
      assert entry, "figure #{fig} missing from manifest.json"
      assert File.exists?(Path.join(@dir, entry["file"])), "#{entry["file"]} missing"
      assert String.starts_with?(entry["caption"], "Figure #{fig}"), "#{fig}: #{entry["caption"]}"
    end
  end

  test "assets are cropped figures, not full-page scans" do
    for {fig, e} <- @manifest do
      {w, h} = png_size(Path.join(@dir, e["file"]))
      refute {w, h} == {900, 1350}, "#{fig} is a full-page render"
      [x0, y0, x1, y1] = e["clip"]
      # the clip excludes the running header (<38pt) and the watermark band (>630pt)
      assert y0 >= 38 and y1 <= 632, "#{fig} clip #{inspect(e["clip"])} reaches header/watermark"
      assert abs(w - round((x1 - x0) * e["dpi"] / 72)) <= 2
      assert abs(h - round((y1 - y0) * e["dpi"] / 72)) <= 2
      assert h < 1300 * e["dpi"] / 150, "#{fig} is page height"
    end
  end
end
