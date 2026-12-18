defmodule WorkbenchWeb.NarrationJsTest do
  @moduledoc """
  Runs the node tests for the narrator (`node --test`): the segmenter and player in
  `priv/static/assets/narration.js`, and the `Narrator` hook in `app.js` (the button
  works while the voice list loads; the browser voice reads the whole text when the
  voice service is down; a chapter is read start to end, in order; Stop).
  """
  use ExUnit.Case, async: true

  for file <- ~w(narration.test.mjs narrator_hook.test.mjs) do
    test "#{file} passes (node --test)" do
      case System.find_executable("node") do
        nil ->
          # CI images ship node; locally skip rather than fail if it is absent.
          IO.puts("node not found; skipping #{unquote(file)}")

        node ->
          path = Path.expand("js/" <> unquote(file), __DIR__)
          {out, status} = System.cmd(node, ["--test", path], stderr_to_stdout: true)
          assert status == 0, out
      end
    end
  end
end
