defmodule WorkbenchWeb.Plugs.SecurityHeaders do
  @moduledoc """
  Endpoint-level response headers for *every* response, including `/chat`
  (reverse proxy) and the static lab HTML that bypass the router's
  `put_secure_browser_headers` (issue #94).

  Sets `X-Content-Type-Options`, `Referrer-Policy`, `Permissions-Policy`, a
  CSP limited to the directives that cannot break the app's inline scripts
  (`base-uri`, `object-src`, `frame-ancestors`), and -- only when the app is
  served over HTTPS (`:public_origin` is `https://...`) --
  `Strict-Transport-Security`.

  A full `script-src` policy needs the inline scripts in the root layout moved
  to nonces first; that is tracked in the issue, not done here.
  """
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn =
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("referrer-policy", "strict-origin-when-cross-origin")
      |> put_resp_header(
        "permissions-policy",
        "camera=(), geolocation=(), payment=(), usb=(), microphone=(self)"
      )
      |> put_resp_header(
        "content-security-policy",
        "base-uri 'self'; object-src 'none'; frame-ancestors 'self'"
      )

    if WorkbenchWeb.Endpoint.secure_cookies?() do
      put_resp_header(conn, "strict-transport-security", "max-age=31536000; includeSubDomains")
    else
      conn
    end
  end
end
