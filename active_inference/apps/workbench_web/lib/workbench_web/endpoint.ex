defmodule WorkbenchWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :workbench_web

  @session_options [
    store: :cookie,
    key: "_workbench_web_key",
    signing_salt: "activeinf-salt",
    same_site: "Lax"
  ]

  # Issue #162: Phoenix's default origin check compares only the host, so another
  # port of the same host (e.g. LibreChat on :3080) could drive /live with the
  # session cookie. `WorkbenchWeb.Origin` checks scheme + host + port, in every env.
  @origin_check {WorkbenchWeb.Origin, :socket_origin_allowed?, []}

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: @session_options], check_origin: @origin_check],
    longpoll: [connect_info: [session: @session_options], check_origin: @origin_check]

  plug WorkbenchWeb.Plugs.SecurityHeaders
  plug :force_https

  plug Plug.Static,
    at: "/",
    from: :workbench_web,
    gzip: false,
    only: WorkbenchWeb.static_paths()

  if code_reloading? do
    plug Phoenix.CodeReloader
  end

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  # Issue #124: a body that does not parse, and an /api/ path with no route, fail
  # before a router pipeline picks the format, so the error page followed the Accept
  # header and was HTML for a client that sent none (or `*/*`). /api/ answers in JSON.
  plug :api_format
  plug :parse_body

  plug Plug.MethodOverride
  plug Plug.Head
  plug :runtime_session
  plug WorkbenchWeb.Router

  @doc """
  Session cookie options. `secure` and `max_age` are decided at runtime
  (issue #94): the cookie is `Secure` whenever the app is served over HTTPS
  (`PHX_PUBLIC_ORIGIN=https://...`), and always expires after 14 days.
  """
  @spec session_options() :: keyword()
  def session_options do
    @session_options ++ [secure: secure_cookies?(), max_age: 14 * 24 * 3600]
  end

  @doc "True when the configured public origin is HTTPS (cookies `Secure`, HSTS on)."
  @spec secure_cookies?() :: boolean()
  def secure_cookies? do
    case Application.get_env(:workbench_web, :public_origin) do
      "https://" <> _ -> true
      _ -> false
    end
  end

  # Issue #94: `PHX_FORCE_SSL=true` redirects http to https. It needs a proxy that
  # sets `X-Forwarded-Proto` (without one it would redirect for ever), so it is a
  # choice of the deployment. Loopback requests (health checks) are left alone.
  defp force_https(conn, _opts) do
    if Application.get_env(:workbench_web, :force_ssl, false) and secure_cookies?() do
      %URI{authority: host} = URI.parse(Application.get_env(:workbench_web, :public_origin))

      Plug.SSL.call(
        conn,
        Plug.SSL.init(rewrite_on: [:x_forwarded_proto], host: host, hsts: false, log: false)
      )
    else
      conn
    end
  end

  # A format already set is kept by the error renderer
  # (`Phoenix.Endpoint.RenderErrors`); the router's `accepts` plug sets its own for a
  # route that matches.
  defp api_format(%Plug.Conn{path_info: ["api" | _]} = conn, _opts),
    do: Phoenix.Controller.put_format(conn, "json")

  defp api_format(conn, _opts), do: conn

  @parsers Plug.Parsers.init(
             parsers: [:urlencoded, :multipart, :json],
             pass: ["*/*"],
             json_decoder: Phoenix.json_library()
           )

  # An error raised by a plug of the endpoint reaches the error renderer with the conn
  # the endpoint was called with, before `api_format/2` ran. Wrapped, it carries this
  # conn, as the router does for its own errors.
  defp parse_body(conn, _opts) do
    Plug.Parsers.call(conn, @parsers)
  catch
    kind, reason -> Plug.Conn.WrapperError.reraise(conn, kind, reason, __STACKTRACE__)
  end

  defp runtime_session(conn, _opts) do
    Plug.Session.call(conn, Plug.Session.init(session_options()))
  end
end
