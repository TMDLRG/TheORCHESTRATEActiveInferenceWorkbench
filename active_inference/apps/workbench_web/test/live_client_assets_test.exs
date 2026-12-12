defmodule WorkbenchWeb.LiveClientAssetsTest do
  @moduledoc """
  The browser LiveView/Phoenix clients must be the ones locked in mix.lock (#104:
  a 0.20 client against a 1.x server would break every page, and LiveViewTest
  cannot see that). The client files are vendored from `deps/` and compared byte
  for byte; the layout must not load a pinned CDN copy again.
  """
  use ExUnit.Case, async: true

  @assets Path.expand("../priv/static/assets", __DIR__)

  defp dep_file(dep, rel), do: Path.join(Mix.Project.deps_paths()[dep], rel)

  # A Windows checkout may have CRLF line ends.
  defp read(path), do: path |> File.read!() |> String.replace("\r\n", "\n")

  test "vendored phoenix.min.js equals the locked :phoenix package's client" do
    assert read(Path.join(@assets, "phoenix.min.js")) ==
             read(dep_file(:phoenix, "priv/static/phoenix.min.js"))
  end

  test "vendored phoenix_live_view.min.js equals the locked :phoenix_live_view client" do
    assert read(Path.join(@assets, "phoenix_live_view.min.js")) ==
             read(dep_file(:phoenix_live_view, "priv/static/phoenix_live_view.min.js"))
  end

  test "the client exposes the globals app.js reads (Phoenix.Socket, LiveView.LiveSocket)" do
    lv = File.read!(Path.join(@assets, "phoenix_live_view.min.js"))
    ph = File.read!(Path.join(@assets, "phoenix.min.js"))
    assert String.starts_with?(lv, "var LiveView=")
    assert String.starts_with?(ph, "var Phoenix=")
    assert lv =~ "LiveSocket"
    app = File.read!(Path.join(@assets, "app.js"))
    assert app =~ "window.Phoenix"
    assert app =~ "window.LiveView"
  end

  test "layouts load the vendored clients, not a CDN copy" do
    layouts = File.read!(Path.expand("../lib/workbench_web/components/layouts.ex", __DIR__))
    assert layouts =~ ~s(~p"/assets/phoenix_live_view.min.js")
    assert layouts =~ ~s(~p"/assets/phoenix.min.js")
    refute layouts =~ "npm/phoenix_live_view@"
    refute layouts =~ "npm/phoenix@"
  end
end
