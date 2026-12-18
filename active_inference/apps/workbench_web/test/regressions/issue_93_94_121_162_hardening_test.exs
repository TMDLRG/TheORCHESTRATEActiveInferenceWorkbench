defmodule WorkbenchWeb.Regressions.TransportHardeningTest do
  @moduledoc """
  #93  speech proxy: cross-site forms, unbounded text, side-effecting GET
  #94  Secure cookie / HSTS / CSP on every response, SRI, Host-header bookmarklet
  #121 MarkdownHelper javascript: links, one <ul> per item, no tables
  #162 /live origin check ignored port and scheme
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2]

  alias WorkbenchWeb.{MarkdownHelper, Origin}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [93, 94, 121, 162]

  @owner "owner-hx-0123456789abcdef"

  defp session_conn do
    build_conn() |> Plug.Test.init_test_session(%{"owner_id" => @owner})
  end

  describe "#93 speech" do
    test "speak needs a session, JSON, and own origin" do
      body = Jason.encode!(%{text: "hello"})

      anon = build_conn() |> Plug.Conn.put_req_header("content-type", "application/json")
      assert post(anon, "/speech/speak", body).status == 401

      form =
        session_conn()
        |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")

      assert post(form, "/speech/speak", "text=hello").status == 415

      cross =
        session_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> Plug.Conn.put_req_header("origin", "http://evil.example")

      assert post(cross, "/speech/speak", body).status == 403
    end

    test "oversize text is 413 and wrong types are 400" do
      conn = session_conn() |> Plug.Conn.put_req_header("content-type", "application/json")

      assert post(conn, "/speech/speak", Jason.encode!(%{text: String.duplicate("a", 100_000)})).status ==
               413

      conn = session_conn() |> Plug.Conn.put_req_header("content-type", "application/json")
      assert post(conn, "/speech/speak", Jason.encode!(%{text: "hi", voice: %{}})).status == 400
    end

    test "narrate is no longer a GET" do
      assert get(session_conn(), "/speech/narrate/chapter/1").status in [404, 405]
    end
  end

  describe "#94 headers and cookie" do
    test "every response carries the hardening headers, including static assets" do
      for path <- ["/assets/app.js", "/learn"] do
        conn = get(session_conn(), path)
        assert get_resp_header(conn, "x-content-type-options") == ["nosniff"], path
        assert [csp] = get_resp_header(conn, "content-security-policy"), path
        assert csp =~ "frame-ancestors 'self'"
        assert get_resp_header(conn, "permissions-policy") != [], path
      end
    end

    test "session cookie is bounded and Secure when served over https" do
      conn = get(build_conn(), "/learn")

      cookie =
        conn |> Plug.Conn.get_resp_header("set-cookie") |> Enum.join(";") |> String.downcase()

      assert cookie =~ "max-age="
      assert cookie =~ "httponly"
      refute cookie =~ "secure"

      old = Application.get_env(:workbench_web, :public_origin)
      Application.put_env(:workbench_web, :public_origin, "https://workbench.example")
      on_exit(fn -> Application.put_env(:workbench_web, :public_origin, old) end)

      conn = get(build_conn(), "/learn")

      cookie =
        conn |> Plug.Conn.get_resp_header("set-cookie") |> Enum.join(";") |> String.downcase()

      assert cookie =~ "secure"
      assert get_resp_header(conn, "strict-transport-security") != []
    end

    test "CDN scripts have SRI" do
      html = html_response(get(session_conn(), "/learn"), 200)

      # Phoenix + LiveView clients are vendored (same origin, byte-compared with
      # deps/ in live_client_assets_test); third-party CDN assets need SRI.
      for needle <- ["phoenix.min.js", "phoenix_live_view.min.js"] do
        [tag] = Regex.run(~r/<script[^>]*#{Regex.escape(needle)}[^>]*>/s, html)
        assert tag =~ ~s(src="/assets/), needle
        refute tag =~ "cdn.jsdelivr.net", needle
      end

      # litegraph.js is vendored too (same origin) and keeps its pinned SRI; KaTeX
      # is still loaded from the CDN.
      for needle <- ["litegraph.core.min.js", "litegraph.css", "katex.min.js", "katex.min.css"] do
        [tag] = Regex.run(~r/<(?:script|link)[^>]*#{Regex.escape(needle)}[^>]*>/s, html)
        assert tag =~ ~s(integrity="sha384-), needle
      end
    end

    test "a forged Host header cannot redirect the voice bookmarklet" do
      conn = build_conn() |> Map.put(:host, "evil.example") |> get("/learn/voice-autoplay")
      body = response(conn, 200)
      refute body =~ "evil.example"
    end
  end

  describe "#162 websocket origin" do
    test "scheme + host + port are all checked" do
      port = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint)[:http][:port]
      allow = fn s -> Origin.socket_origin_allowed?(URI.parse(s)) end

      assert allow.("http://localhost:#{port}")
      assert allow.("http://127.0.0.1:#{port}")
      refute allow.("http://localhost:3080"), "LibreChat's port must not drive /live"
      refute allow.("https://localhost:9999")
      refute allow.("http://evil.example:#{port}")
      refute allow.("null")
    end

    test "the /live socket is wired to it for websocket and longpoll" do
      [{"/live", Phoenix.LiveView.Socket, opts}] =
        Enum.filter(WorkbenchWeb.Endpoint.__sockets__(), &(elem(&1, 0) == "/live"))

      for transport <- [:websocket, :longpoll] do
        assert opts[transport][:check_origin] == {Origin, :socket_origin_allowed?, []}
      end

      conn =
        Plug.Test.conn(:get, "/live/websocket")
        |> Plug.Conn.put_req_header("origin", "http://localhost:3080")

      checked =
        Phoenix.Socket.Transport.check_origin(
          conn,
          Phoenix.LiveView.Socket,
          WorkbenchWeb.Endpoint,
          opts[:websocket],
          &Plug.Conn.send_resp/1
        )

      assert checked.halted
      assert checked.status == 403
    end
  end

  describe "#121 MarkdownHelper" do
    defp md(s), do: s |> MarkdownHelper.render() |> Phoenix.HTML.safe_to_string()

    test "hostile link schemes are not rendered as links" do
      for evil <- [
            "javascript:alert(1)",
            "JaVaScRiPt:alert(1)",
            "java\tscript:alert(1)",
            "data:text/html;base64,AAAA",
            "vbscript:x"
          ] do
        html = md("[click](#{evil})")
        refute html =~ "<a", evil
        refute html =~ "href", evil
        assert html =~ "click"
      end

      assert md("[ok](https://example.com/a)") =~ ~s(href="https://example.com/a")
      assert md("[ok](/guide/jido)") =~ ~s(href="/guide/jido")
      assert md("[ok](#frag)") =~ ~s(href="#frag")
    end

    test "consecutive bullets share one list" do
      html = md("- a\n- b\n- c\n\ntext\n\n1. x\n2. y")
      assert length(Regex.scan(~r/<ul>/, html)) == 1
      assert length(Regex.scan(~r/<li>/, html)) == 5
      assert length(Regex.scan(~r/<ol>/, html)) == 1
    end

    test "tables are rendered and escaped" do
      html = md("| H1 | H2 |\n|---|:--:|\n| a | <b>x</b> |\n| c | d |\n\nafter")
      assert html =~ "<table>"
      assert length(Regex.scan(~r/<th>/, html)) == 2
      assert length(Regex.scan(~r/<td>/, html)) == 4
      refute html =~ "<b>x</b>"
      assert html =~ "<p>after</p>"
    end
  end

  describe "#232 proxy hardening" do
    test "voice and rate are length-capped" do
      conn =
        session_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> Plug.Conn.put_req_header("origin", "http://localhost:4002")

      big = String.duplicate("v", 1_000_000)
      assert post(conn, "/speech/speak", Jason.encode!(%{text: "hi", voice: big})).status == 400

      assert post(
               conn,
               "/speech/speak",
               Jason.encode!(%{text: "hi", rate: String.duplicate("9", 100)})
             ).status == 400
    end

    test "the unused /speech/healthz proxy is gone" do
      refute Enum.any?(WorkbenchWeb.Router.__routes__(), &(&1.path == "/speech/healthz"))
    end

    test "the configured public host is trusted on default TLS ports" do
      prev = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint)
      url = Keyword.merge(Keyword.get(prev, :url, []), host: "workbench.example.com")
      Application.put_env(:workbench_web, WorkbenchWeb.Endpoint, Keyword.put(prev, :url, url))

      try do
        assert "https://workbench.example.com:443" in Origin.allowed_origins()
        refute "https://evil.example.com:443" in Origin.allowed_origins()
      after
        Application.put_env(:workbench_web, WorkbenchWeb.Endpoint, prev)
      end
    end
  end
end
