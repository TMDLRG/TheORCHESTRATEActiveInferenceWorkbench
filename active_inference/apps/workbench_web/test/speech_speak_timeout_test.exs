defmodule WorkbenchWeb.SpeechSpeakTimeoutTest do
  @moduledoc """
  `POST /speech/speak` waits for one voice request. A voice slower than real time (XTTS
  on a CPU: 263 s for a cold sentence, 17 to 19 s for a warm one, 609.5 s for a
  997-character segment, 18 December 2026) can need longer than that. A request that
  ran out of time says which limit and what to do, instead of "speech upstream
  unreachable".

  A stub voice service answers `/speak` as the test says: with the service's own 504, or
  not at all (the request then gives up after a short, test-configured wait).
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest

  @endpoint WorkbenchWeb.Endpoint

  defmodule Stub do
    @moduledoc false
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      {:ok, _body, conn} = read_body(conn)

      case Agent.get(:speak_timeout_script, & &1) do
        {:status, 504, body} ->
          conn |> put_resp_content_type("application/json") |> send_resp(504, body)

        :hold ->
          # Never answer: this app's own wait is what ends the request.
          send(:speak_timeout_test, {:held, self()})

          receive do
            :never_sent -> conn
          end
      end
    end
  end

  setup do
    Process.register(self(), :speak_timeout_test)

    start_supervised!(%{
      id: :script,
      start: {Agent, :start_link, [fn -> :hold end, [name: :speak_timeout_script]]}
    })

    start_supervised!({Bandit, plug: Stub, port: 17_712, ip: {127, 0, 0, 1}})
    prev = Application.get_env(:workbench_web, :voice_http_timeout_ms)

    on_exit(fn ->
      if prev,
        do: Application.put_env(:workbench_web, :voice_http_timeout_ms, prev),
        else: Application.delete_env(:workbench_web, :voice_http_timeout_ms)
    end)

    {:ok, owner: "speak-timeout-owner-#{System.unique_integer([:positive])}-0123456789"}
  end

  defp speak(ctx) do
    build_conn()
    |> Plug.Test.init_test_session(%{"owner_id" => ctx.owner})
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Plug.Conn.put_req_header("origin", "http://localhost:4002")
    |> post("/speech/speak", Jason.encode!(%{text: "hello", voice: "xtts_female_warm"}))
  end

  test "when this request gives up waiting it says so, with the limit and what to do", ctx do
    Application.put_env(:workbench_web, :voice_http_timeout_ms, 300)
    conn = speak(ctx)

    assert conn.status == 504
    assert ["application/json" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    body = Jason.decode!(conn.resp_body)
    assert body["error"] == "synthesis_timed_out"
    assert body["limit_s"] == 0.3
    assert body["detail"] =~ "did not finish within 0.3 s"
    assert body["detail"] =~ "slower than real time"
    assert body["detail"] =~ "use a Piper voice"
    assert body["detail"] =~ "POST /speech/submit"
    refute body["detail"] =~ "unreachable"

    # The request did reach the service, which was still at work on it (the stub is
    # stopped with the test, so nothing answers a request that is no longer there).
    assert_received {:held, _handler}
  end

  test "the service's own 504 (its limit, its advice) reaches the caller as JSON", ctx do
    service_says = %{
      detail:
        "The voice xtts_female_warm did not finish within 588 s, so /speak stopped it. " <>
          "To have this read: use a faster voice (piper_jenny), send a shorter text, or " <>
          "raise VOICE_SPEAK_TIMEOUT_MAX_S (now 1800 s, the most /speak ever waits).",
      error: "synthesis_timed_out",
      limit_s: 588,
      faster_voice: "piper_jenny"
    }

    Agent.update(:speak_timeout_script, fn _ -> {:status, 504, Jason.encode!(service_says)} end)
    conn = speak(ctx)

    assert conn.status == 504
    assert ["application/json" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    assert Jason.decode!(conn.resp_body) == Jason.decode!(Jason.encode!(service_says))
  end
end
