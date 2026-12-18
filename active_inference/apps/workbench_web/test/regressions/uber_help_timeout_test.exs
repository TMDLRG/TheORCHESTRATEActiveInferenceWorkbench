defmodule WorkbenchWeb.Regressions.UberHelpTimeoutTest do
  @moduledoc """
  A model server that is running but slower than the drawer's time limit was reported
  as not running. Seen on 18 December 2026 with the local Qwen 3.6 on a loaded
  machine: the first question on a session page (1,771 prompt tokens) needed more
  than the 45 s limit; the drawer said "qwen upstream unreachable" with the hint to
  start Qwen, which was running. The same question asked again was answered in 21 s.

  A timeout is now its own answer (504, "qwen timed out"); a server that does not
  accept the connection is still "unreachable".
  """
  use WorkbenchWeb.ConnCase, async: false

  alias WorkbenchWeb.Qwen.Client

  # Accepts connections and reads the request, but never answers.
  defp silent_server do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(socket)
    me = self()

    pid =
      spawn(fn ->
        {:ok, s} = :gen_tcp.accept(socket)
        {:ok, _request} = :gen_tcp.recv(s, 0)
        send(me, :request_received)
        receive do: (:stop -> :gen_tcp.close(s))
      end)

    on_exit(fn ->
      send(pid, :stop)
      :gen_tcp.close(socket)
    end)

    port
  end

  defp use_port(port) do
    Application.put_env(:workbench_web, :qwen_port, port)
    on_exit(fn -> Application.delete_env(:workbench_web, :qwen_port) end)
  end

  test "a server that takes too long is a timeout, not unreachable" do
    use_port(silent_server())

    assert {:error, :timeout} = Client.chat("s", "u", timeout: 300)
    assert_received :request_received
  end

  test "a port nobody listens on is still unreachable" do
    {:ok, socket} = :gen_tcp.listen(0, [:binary])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    use_port(port)

    # Longer than the client's 5 s connect limit: Windows takes about 2 s to refuse a
    # loopback connection, and a request limit shorter than that ends as a timeout.
    assert {:error, :unreachable} = Client.chat("s", "u", timeout: 10_000)
  end

  test "the drawer is told Qwen timed out, not to start it" do
    use_port(silent_server())
    Application.put_env(:workbench_web, :uber_help_timeout_ms, 300)
    on_exit(fn -> Application.delete_env(:workbench_web, :uber_help_timeout_ms) end)

    conn =
      build_conn()
      |> Plug.Test.init_test_session(%{"owner_id" => "owner-timeout-0123456789"})
      |> put_req_header("content-type", "application/json")
      |> post("/api/uber-help", Jason.encode!(%{user_msg: "hi", page_type: "guide"}))

    body = json_response(conn, 504)
    assert body["error"] == "qwen timed out"
    refute body["hint"] =~ "start_qwen"
  end
end
