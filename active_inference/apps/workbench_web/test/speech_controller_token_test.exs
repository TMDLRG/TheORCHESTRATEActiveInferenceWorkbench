defmodule WorkbenchWeb.SpeechControllerTokenTest do
  @moduledoc """
  #22: the voice service is secure by default and requires `VOICE_API_TOKEN`; the
  Phoenix `/speech/*` proxy must send it. A stub upstream records the header.
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest

  @endpoint WorkbenchWeb.Endpoint
  @owner "owner-token-0123456789abcdef"

  defmodule Stub do
    @moduledoc false
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      auth = get_req_header(conn, "authorization")
      {:ok, body, conn} = read_body(conn)
      send(:speech_token_test, {:upstream, conn.request_path, auth, body})

      case {System.get_env("VOICE_API_TOKEN"), auth} do
        {tok, ["Bearer " <> given]} when given == tok ->
          conn |> put_resp_content_type("audio/wav") |> send_resp(200, "RIFFfake")

        _ ->
          conn |> send_resp(401, ~s({"detail":"unauthorized"}))
      end
    end
  end

  setup do
    Process.register(self(), :speech_token_test)
    start_supervised!({Bandit, plug: Stub, port: 17_712, ip: {127, 0, 0, 1}})
    prev = System.get_env("VOICE_API_TOKEN")

    on_exit(fn ->
      if prev,
        do: System.put_env("VOICE_API_TOKEN", prev),
        else: System.delete_env("VOICE_API_TOKEN")
    end)

    :ok
  end

  defp speak do
    build_conn()
    |> Plug.Test.init_test_session(%{"owner_id" => @owner})
    |> Plug.Conn.put_req_header("content-type", "application/json")
    |> Plug.Conn.put_req_header("origin", "http://localhost:4002")
    |> post("/speech/speak", Jason.encode!(%{text: "hello"}))
  end

  test "upstream_headers/0 carries the bearer token only when one is configured" do
    System.delete_env("VOICE_API_TOKEN")
    refute List.keymember?(WorkbenchWeb.SpeechController.upstream_headers(), ~c"authorization", 0)
    System.put_env("VOICE_API_TOKEN", "")
    refute List.keymember?(WorkbenchWeb.SpeechController.upstream_headers(), ~c"authorization", 0)
    System.put_env("VOICE_API_TOKEN", "s3cret")

    assert {~c"authorization", ~c"Bearer s3cret"} in WorkbenchWeb.SpeechController.upstream_headers()
  end

  test "end to end against a token-enforcing upstream: with the token the proxy works" do
    System.put_env("VOICE_API_TOKEN", "s3cret")
    conn = speak()
    assert conn.status == 200
    assert conn.resp_body == "RIFFfake"
    assert_received {:upstream, "/speak", ["Bearer s3cret"], _body}
  end

  test "without the token the upstream refuses (401) and the proxy does not invent one" do
    System.delete_env("VOICE_API_TOKEN")
    conn = speak()
    assert conn.status == 401
    assert_received {:upstream, "/speak", [], _body}
  end

  # The voice list may be kept by the browser for a few minutes; the server itself
  # caches nothing, and a refusal must never be kept anywhere.
  test "only a successful voice list may be cached" do
    voices = fn ->
      build_conn()
      |> Plug.Test.init_test_session(%{"owner_id" => @owner})
      |> get("/speech/voices")
    end

    System.put_env("VOICE_API_TOKEN", "s3cret")
    ok = voices.()
    assert ok.status == 200
    assert Plug.Conn.get_resp_header(ok, "cache-control") == ["private, max-age=300"]

    System.delete_env("VOICE_API_TOKEN")
    refused = voices.()
    assert refused.status == 401
    assert Plug.Conn.get_resp_header(refused, "cache-control") == ["no-store"]
  end

  test "the token never reaches the browser" do
    System.put_env("VOICE_API_TOKEN", "s3cret-never-leak")
    conn = speak()
    refute conn.resp_body =~ "s3cret-never-leak"
    refute inspect(conn.resp_headers) =~ "s3cret-never-leak"
  end
end
