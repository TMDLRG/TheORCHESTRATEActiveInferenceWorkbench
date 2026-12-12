defmodule WorkbenchWeb.Regressions.Issue94And230Test do
  @moduledoc """
  #94  pages had no script policy; http was never redirected.
  #230 a new cookie reset the rate limit, and one client could hold every slot.
  #231 port 80 of the same host passed the origin check.
  #232 voice/rate were unbounded and the voices proxy was open to anybody.
  """
  use WorldModels.MnesiaCase, async: false
  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]

  alias WorkbenchWeb.{ClientIp, Origin, RateLimit}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [92, 94, 230, 231, 232]
  @owner "owner-sec-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp put_env(key, value) do
    old = Application.fetch_env(:workbench_web, key)
    Application.put_env(:workbench_web, key, value)

    on_exit(fn ->
      case old do
        {:ok, v} -> Application.put_env(:workbench_web, key, v)
        :error -> Application.delete_env(:workbench_web, key)
      end
    end)
  end

  defp session_conn, do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => @owner})

  describe "#94 script policy" do
    test "every script on a page has the nonce, and no page has inline handlers" do
      nonces =
        for path <- [
              "/",
              "/learn",
              "/learn/chapter/1",
              "/learn/session/1/s1_what_is_ai",
              "/builder/new",
              "/cookbook",
              "/labs",
              "/studio/new",
              "/learn/chat-bridge/chapter/1",
              "/learn/voice-autoplay"
            ] do
          conn = get(build_conn(), path)
          html = html_response(conn, 200)
          [csp] = get_resp_header(conn, "content-security-policy")
          [nonce] = Regex.run(~r/script-src 'nonce-([^']+)';/, csp, capture: :all_but_first)
          refute csp =~ "unsafe"

          for [tag] <- Regex.scan(~r/<script[^>]*>/, html),
              do: assert(tag =~ ~s(nonce="#{nonce}"), path <> tag)

          refute html =~ ~r/<[^>]*\son[a-z]+=/, path
          nonce
        end

      assert Enum.uniq(nonces) == nonces
    end
  end

  describe "#94 https" do
    test "http is redirected when asked to, but never in a loop" do
      put_env(:public_origin, "https://workbench.example")
      refute get(build_conn(), "/learn").status == 301

      put_env(:force_ssl, true)
      conn = get(%{build_conn() | host: "workbench.example"}, "/learn")
      assert redirected_to(conn, 301) == "https://workbench.example/learn"

      conn =
        %{build_conn() | host: "workbench.example"}
        |> put_req_header("x-forwarded-proto", "https")
        |> get("/learn")

      assert conn.status == 200
      assert get(%{build_conn() | host: "localhost"}, "/learn").status == 200
    end
  end

  describe "#230 limits" do
    defp acquire(owner, client, opts \\ []) do
      RateLimit.acquire(
        :sec_test,
        owner,
        Keyword.merge(
          [per_minute: 2, client_per_minute: 4, max_concurrent: 2, client: client],
          opts
        )
      )
    end

    defp id, do: "o#{System.unique_integer([:positive])}"

    test "new owner ids do not reset the client's limit" do
      client = id()

      for _ <- 1..4 do
        {:ok, ref} = acquire(id(), client)
        RateLimit.release(ref)
      end

      assert {:error, {:rate_limited, _}} = acquire(id(), client)
      assert {:ok, ref} = acquire(id(), id())
      RateLimit.release(ref)
    end

    test "one client cannot hold every slot" do
      client = id()
      {:ok, a} = acquire(id(), client)
      assert {:error, {:busy, _}} = acquire(id(), client)
      assert {:ok, b} = acquire(id(), id())
      Enum.each([a, b], &RateLimit.release/1)
    end

    test "old entries are dropped" do
      {:ok, ref} = acquire(id(), id())
      RateLimit.release(ref)

      :sys.replace_state(RateLimit, fn s ->
        %{s | hits: Map.new(s.hits, fn {k, ts} -> {k, Enum.map(ts, &(&1 - 120_000))} end)}
      end)

      send(RateLimit, :prune)
      assert :sys.get_state(RateLimit).hits == %{}
    end

    test "the client address: the peer, unless a proxy header is configured" do
      conn = %{build_conn() | remote_ip: {203, 0, 113, 9}}
      spoof = put_req_header(conn, "cf-connecting-ip", "198.51.100.7")
      assert ClientIp.key(spoof) == "203.0.113.9"

      put_env(:client_ip_header, "CF-Connecting-IP")
      assert ClientIp.key(spoof) == "198.51.100.7"
      assert ClientIp.key(put_req_header(conn, "cf-connecting-ip", "junk")) == "203.0.113.9"

      a = %{conn | remote_ip: {0x2001, 0xDB8, 1, 2, 3, 4, 5, 6}}
      b = %{conn | remote_ip: {0x2001, 0xDB8, 1, 2, 9, 9, 9, 9}}
      assert ClientIp.key(a) == ClientIp.key(b)

      assert ClientIp.key(%{conn | remote_ip: {0, 0, 0, 0, 0, 0xFFFF, 0xCB00, 0x7109}}) ==
               "203.0.113.9"
    end
  end

  describe "#231 #232 origins" do
    setup do
      endpoint = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint)

      put_env(
        WorkbenchWeb.Endpoint,
        Keyword.put(endpoint, :url, host: "workbench.example", port: 80, scheme: "http")
      )
    end

    test "only the port we listen on counts" do
      port = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint)[:http][:port]
      allow = &Origin.socket_origin_allowed?(URI.parse(&1))
      refute allow.("http://localhost")
      refute allow.("http://workbench.example")
      assert allow.("http://workbench.example:#{port}")
      assert allow.("https://workbench.example"), "a TLS proxy for our own host"
      refute allow.("https://localhost")
    end

    test "a public host without its origin is reported at boot" do
      put_env(:public_origin, nil)
      assert capture_log(&Origin.warn_if_unset/0) =~ "PHX_PUBLIC_ORIGIN"
      put_env(:public_origin, "https://workbench.example")
      assert capture_log(&Origin.warn_if_unset/0) == ""
      assert Origin.socket_origin_allowed?(URI.parse("https://workbench.example"))
    end
  end

  describe "#232 speech" do
    test "voice and rate are bounded" do
      for field <- ["voice", "rate"] do
        body = Jason.encode!(%{"text" => "hi", field => String.duplicate("a", 1_000)})

        conn =
          session_conn()
          |> put_req_header("content-type", "application/json")
          |> post("/speech/speak", body)

        assert json_response(conn, 400)["error"] =~ "too long"
      end
    end

    test "voices needs a session and healthz is gone" do
      assert get(build_conn(), "/speech/voices").status == 401
      assert get(build_conn(), "/speech/healthz").status == 404
    end
  end
end
