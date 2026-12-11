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

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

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

  defp runtime_session(conn, _opts) do
    Plug.Session.call(conn, Plug.Session.init(session_options()))
  end
end
