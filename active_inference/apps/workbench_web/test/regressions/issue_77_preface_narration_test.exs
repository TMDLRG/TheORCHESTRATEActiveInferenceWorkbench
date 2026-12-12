defmodule WorkbenchWeb.Regressions.Issue77PrefaceNarrationTest do
  @moduledoc """
  #77: the chapter narrator's browser-TTS fallback fetched the nonexistent
  `/book/chapters/ch00.txt` for the preface.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [77]

  @priv Path.expand("../../priv", __DIR__)

  test "the narrator fallback maps chapter 0 to preface.txt, which is served" do
    js = File.read!(Path.join(@priv, "static/assets/app.js"))
    assert js =~ ~s(num === 0 ? "/book/chapters/preface.txt")
    assert File.exists?(Path.join(@priv, "static/book/chapters/preface.txt"))
    refute File.exists?(Path.join(@priv, "static/book/chapters/ch00.txt"))
  end
end
