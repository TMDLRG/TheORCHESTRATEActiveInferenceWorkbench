defmodule WorkbenchWeb.Plugs.PageCsp do
  @moduledoc """
  Script policy for the app's own pages (issue #94): only `<script>` tags that
  carry this response's nonce run. Inline event handlers, `javascript:` links and
  injected script tags do not.

  It is a router plug, not part of `WorkbenchWeb.Plugs.SecurityHeaders`, because
  `/chat` (LibreChat) and the static `/learninglabs/*.html` files have inline
  scripts of their own and cannot carry a nonce.
  """
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    nonce = Base.encode64(:crypto.strong_rand_bytes(18))

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header(
      "content-security-policy",
      "script-src 'nonce-#{nonce}'; base-uri 'self'; object-src 'none'; frame-ancestors 'self'"
    )
  end
end
