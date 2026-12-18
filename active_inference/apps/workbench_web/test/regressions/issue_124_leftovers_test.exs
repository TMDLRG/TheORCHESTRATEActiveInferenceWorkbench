defmodule WorkbenchWeb.Regressions.Issue124Test do
  @moduledoc "#124: JSON API errors were HTML, LevelBadge crashed on nil/strings and showed L0, ActionPacket accepted t < 0 / non-binary agent ids."
  use ExUnit.Case, async: true
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorkbenchWeb.Components.LevelBadge

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [124]

  test "unknown /api route with Accept: application/json is a JSON 404" do
    conn =
      build_conn()
      |> Plug.Conn.put_req_header("accept", "application/json")
      |> get("/api/does-not-exist")

    assert conn.status == 404
    assert [ctype] = Plug.Conn.get_resp_header(conn, "content-type")
    assert ctype =~ "application/json"
    assert %{"errors" => %{"detail" => "Not Found"}} = Jason.decode!(conn.resp_body)
  end

  test "malformed JSON body is a JSON 400" do
    {400, headers, body} =
      assert_error_sent 400, fn ->
        build_conn()
        |> Plug.Conn.put_req_header("accept", "application/json")
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> post("/api/uber-help", "{not json")
      end

    assert {"content-type", ctype} = List.keyfind(headers, "content-type", 0)
    assert ctype =~ "application/json"
    assert %{"errors" => _} = Jason.decode!(body)
  end

  # The errors above came back as HTML when the client sent no Accept header, or `*/*`:
  # they happen before the router's pipeline picks the format.
  test "with no Accept header, or */*, an unknown /api route is a JSON 404" do
    for accept <- [nil, "*/*"] do
      conn = build_conn()
      conn = if accept, do: Plug.Conn.put_req_header(conn, "accept", accept), else: conn
      conn = get(conn, "/api/nope")

      assert conn.status == 404, inspect(accept)
      assert [ctype] = Plug.Conn.get_resp_header(conn, "content-type")
      assert ctype =~ "application/json", inspect(accept)
      assert %{"errors" => %{"detail" => "Not Found"}} = Jason.decode!(conn.resp_body)
    end
  end

  test "with no Accept header a malformed JSON body is a JSON 400" do
    {400, headers, body} =
      assert_error_sent 400, fn ->
        build_conn()
        |> Plug.Conn.put_req_header("content-type", "application/json")
        |> post("/api/uber-help", "{bad")
      end

    assert {"content-type", ctype} = List.keyfind(headers, "content-type", 0)
    assert ctype =~ "application/json"
    assert %{"errors" => %{"detail" => "Bad Request"}} = Jason.decode!(body)
  end

  test "pages outside /api/ keep their HTML error pages" do
    conn = get(build_conn(), "/no-such-page")
    assert conn.status == 404
    assert [ctype] = Plug.Conn.get_resp_header(conn, "content-type")
    assert ctype =~ "text/html"
  end

  test "LevelBadge tolerates bad input and has no level 0" do
    for bad <- [nil, "3", 0, 9] do
      html = render_component(&LevelBadge.level_badge/1, level: bad)
      assert html =~ "level-badge"
      refute html =~ "Curious Dabbler"
    end

    assert render_component(&LevelBadge.level_badge/1, level: 3) =~ "L3"
  end

  test "ActionPacket validates t and agent_id" do
    b = Blanket.maze_default()
    action = hd(b.action_vocabulary)

    assert %ActionPacket{t: 0} =
             ActionPacket.new(%{t: 0, action: action, agent_id: "a", blanket: b})

    assert_raise ArgumentError, fn ->
      ActionPacket.new(%{t: -5, action: action, agent_id: "a", blanket: b})
    end

    assert_raise ArgumentError, fn ->
      ActionPacket.new(%{t: 0, action: action, agent_id: opaque(123), blanket: b})
    end
  end

  # Hide a deliberately wrong type from the compiler's type check, so the test can pass
  # it at run time without a warning (`mix q` fails on warnings, #78).
  defp opaque(term), do: :erlang.binary_to_term(:erlang.term_to_binary(term))
end
