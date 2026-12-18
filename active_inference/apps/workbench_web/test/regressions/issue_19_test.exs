defmodule WorkbenchWeb.Regressions.Issue19Test do
  @moduledoc "#19 reflected XSS via chat bridge ?agent= and ChatProxy query string."
  use WorkbenchWeb.ConnCase, async: true

  @moduletag issue: [19]

  @payload "<img src=x onerror=alert(1)>"

  describe "chat bridge ?agent=" do
    test "markup in ?agent= is never reflected", %{conn: conn} do
      conn = get(conn, "/learn/chat-bridge/chapter/1", %{"agent" => @payload})
      body = html_response(conn, 200)
      refute body =~ "<img src=x"
      refute body =~ "onerror=alert(1)>"
    end

    test "attribute/quote breakouts are not reflected either", %{conn: conn} do
      conn =
        get(conn, "/learn/chat-bridge/chapter/1", %{"agent" => "\"><script>alert(1)</script>"})

      body = html_response(conn, 200)
      refute body =~ "<script>alert(1)</script>"
    end

    test "a legitimate agent slug still renders", %{conn: conn} do
      conn = get(conn, "/learn/chat-bridge/chapter/1", %{"agent" => "aif-tutor-real"})
      assert html_response(conn, 200) =~ "aif-tutor-real"
    end
  end

  describe "ChatProxy (/chat)" do
    test "raw query string payload is neutralised in JS and href", %{conn: _conn} do
      conn =
        Plug.Test.conn(:get, "/chat")
        |> Map.put(:query_string, "x=" <> @payload <> "&y=\"</script><script>alert(2)</script>")
        |> WorkbenchWeb.ChatProxy.call([])

      assert conn.status == 200
      body = conn.resp_body
      refute body =~ "<img src=x"
      refute body =~ "onerror=alert(1)>"
      refute body =~ "</script><script>alert(2)"
      refute body =~ "y=\"<"
      _ = conn
    end

    test "a normal query string is preserved (percent-encoded)", %{conn: _} do
      conn =
        Plug.Test.conn(:get, "/chat")
        |> Map.put(:query_string, "agent_id=abc123")
        |> WorkbenchWeb.ChatProxy.call([])

      assert conn.resp_body =~ "agent_id=abc123"
    end
  end
end
