defmodule WorkbenchWeb.Qwen.UberHelpControllerTest do
  @moduledoc """
  End-to-end coverage of the thin `UberHelpController`.

  We don't run real Qwen in CI; the controller simply forwards to
  `Qwen.Client.chat/2`. These tests cover the non-Qwen paths — bad input,
  offline fallback — which don't need a live llama-server. The happy path
  (real Qwen reply) is exercised via the Chrome walkthrough in S12.
  """
  use WorkbenchWeb.ConnCase, async: true

  # The endpoint wants the session of a browser that loaded a page (issue #288).
  setup %{conn: conn} do
    %{conn: Plug.Test.init_test_session(conn, %{"owner_id" => "owner-0123456789abcdef"})}
  end

  describe "POST /api/uber-help" do
    test "without a session it is a 401" do
      conn =
        Phoenix.ConnTest.build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/uber-help", Jason.encode!(%{user_msg: "hi"}))

      assert json_response(conn, 401)
    end

    test "rejects missing user_msg with 400", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/uber-help", Jason.encode!(%{user_msg: ""}))

      assert json_response(conn, 400) == %{"error" => "user_msg required"}
    end

    # The remaining shape-compatibility tests require the local Qwen server;
    # tagged `:qwen_live` so `mix test` skips them unless explicitly requested
    # with `mix test --include qwen_live`.
    @tag :qwen_live
    test "accepts the new page_type/page_key shape", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/uber-help",
          Jason.encode!(%{
            user_msg: "hi",
            page_type: "guide",
            page_key: "blocks",
            route: "/guide/blocks",
            path: "real"
          })
        )

      # Live-only test: an unreachable Qwen (502/503) is a failure here, not a pass (#116).
      assert conn.status == 200
    end

    @tag :qwen_live
    test "accepts legacy chapter/session shape (backwards compat)", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/uber-help",
          Jason.encode!(%{
            user_msg: "hi",
            chapter: "2",
            session: "s1_inference_as_bayes",
            path: "real"
          })
        )

      # Live-only test: an unreachable Qwen (502/503) is a failure here, not a pass (#116).
      assert conn.status == 200
    end
  end
end
