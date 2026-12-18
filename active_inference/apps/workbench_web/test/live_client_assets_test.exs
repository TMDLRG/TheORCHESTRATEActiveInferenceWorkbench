defmodule WorkbenchWeb.LiveClientAssetsTest do
  @moduledoc """
  The browser LiveView/Phoenix clients must be the ones locked in mix.lock (#104:
  a 0.20 client against a 1.x server would break every page, and LiveViewTest
  cannot see that). The client files are vendored from `deps/` and compared byte
  for byte; the layout must not load a pinned CDN copy again.

  litegraph.js (the Builder canvas) is vendored from its npm package under
  `priv/static/assets/vendor/litegraph/`: the files must keep the sha384 the
  layout pins, and the app must serve them (it used to load them from a CDN).
  """
  use ExUnit.Case, async: true
  import Phoenix.ConnTest

  @endpoint WorkbenchWeb.Endpoint
  @assets Path.expand("../priv/static/assets", __DIR__)

  # sha384 (base64) of the npm package's files, as the page's `integrity` pins them.
  @litegraph %{
    "litegraph.core.min.js" => "uc3L53Nk7hEg1CBQbi/28P3iDt8sSQ8R4x1s3XjD3jCf4+i2MDJlqe/iqz7hxXEv",
    "litegraph.css" => "ARYiVAOBpxtGcCrhM11G/uIFH+5NFY0+/uPTFEEtBReBMHd7R3PVxHrgTrNUeONU"
  }

  defp dep_file(dep, rel), do: Path.join(Mix.Project.deps_paths()[dep], rel)

  # A Windows checkout may have CRLF line ends.
  defp read(path), do: path |> File.read!() |> String.replace("\r\n", "\n")

  defp litegraph_path(file), do: Path.join([@assets, "vendor", "litegraph", file])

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

  describe "vendored litegraph.js 0.7.18 (the Builder canvas)" do
    test "the vendored files are the pinned ones, byte for byte" do
      for {file, sha384} <- @litegraph do
        # Read raw: a CRLF copy is a different file, and the browser would refuse it.
        digest = :crypto.hash(:sha384, File.read!(litegraph_path(file))) |> Base.encode64()
        assert digest == sha384, file
      end

      license = File.read!(litegraph_path("LICENSE"))
      assert license =~ "Copyright (C) 2013 by Javi Agenjo"
      assert license =~ "Permission is hereby granted, free of charge"

      readme = File.read!(litegraph_path("README.md"))
      assert readme =~ "0.7.18"
      for {_file, sha384} <- @litegraph, do: assert(readme =~ sha384)
    end

    test "the layout loads the local copies with the pinned integrity, not the CDN" do
      layouts = File.read!(Path.expand("../lib/workbench_web/components/layouts.ex", __DIR__))

      for {file, sha384} <- @litegraph do
        assert layouts =~ ~s(~p"/assets/vendor/litegraph/#{file}"), file
        assert layouts =~ ~s(integrity="sha384-#{sha384}"), file
      end

      refute layouts =~ "npm/litegraph"

      html = build_conn() |> get("/learn") |> html_response(200)
      refute html =~ "cdn.jsdelivr.net/npm/litegraph"

      for {file, sha384} <- @litegraph do
        [tag] = Regex.run(~r/<(?:script|link)[^>]*litegraph\/#{Regex.escape(file)}[^>]*>/s, html)
        assert tag =~ ~s(="/assets/vendor/litegraph/#{file}"), tag
        assert tag =~ ~s(integrity="sha384-#{sha384}"), tag
      end
    end

    test "the app serves both files with their content types" do
      for {file, type} <- [
            {"litegraph.core.min.js", "text/javascript"},
            {"litegraph.css", "text/css"}
          ] do
        conn = get(build_conn(), "/assets/vendor/litegraph/#{file}")
        assert conn.status == 200, file
        assert [content_type] = Plug.Conn.get_resp_header(conn, "content-type")
        assert String.starts_with?(content_type, type), content_type
        assert conn.resp_body == File.read!(litegraph_path(file))
      end
    end
  end
end
