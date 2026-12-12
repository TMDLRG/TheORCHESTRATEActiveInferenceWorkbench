defmodule WorkbenchWeb.Origin do
  @moduledoc """
  Scheme + host + port origin policy (issues #94, #162).

  Phoenix's built-in `check_origin: true` compares only the host, so a page on
  another *port* of the same host (for example the documented LibreChat at
  `:3080`) could open `/live` with the workbench session cookie. This module
  decides which full origins (`scheme://host:port`) may talk to the app:

    * the configured `:public_origin` (`PHX_PUBLIC_ORIGIN`), and any
      `config :workbench_web, :allowed_origins, [...]`;
    * the endpoint's own host and loopback names, over http/https, on the
      port the endpoint listens on. The configured `:url` port does not count: it
      says where links point, and on port 80 of the same host may be somebody
      else's page (issue #231).

    * `https://PHX_HOST` on the default port, when that is not a loopback name
      (issue #232). Any other address that a proxy presents to browsers needs
      `PHX_PUBLIC_ORIGIN`, which also turns on Secure cookies and HSTS;
      `warn_if_unset/0` says so at boot.

  Everything else -- including the same host on a different port -- is denied.
  """

  @loopback ["localhost", "127.0.0.1", "::1"]

  @doc """
  `check_origin` callback for the `/live` socket (`{WorkbenchWeb.Origin,
  :socket_origin_allowed?, []}`). Receives the parsed `Origin` header.
  """
  @spec socket_origin_allowed?(URI.t()) :: boolean()
  def socket_origin_allowed?(%URI{scheme: scheme, host: host, port: port})
      when is_binary(scheme) and is_binary(host) do
    allowed?(scheme, host, port)
  end

  def socket_origin_allowed?(_), do: false

  @doc """
  True when the `Origin` header value (a string) is allowed for requests to
  `conn`: either it equals the request's own origin or it is in the allow list.
  A missing header is the caller's decision (non-browser clients).
  """
  @spec request_origin_allowed?(Plug.Conn.t(), String.t()) :: boolean()
  def request_origin_allowed?(%Plug.Conn{} = conn, origin) when is_binary(origin) do
    case URI.parse(origin) do
      %URI{scheme: s, host: h, port: p} when is_binary(s) and is_binary(h) ->
        own? = s == Atom.to_string(conn.scheme) and h == conn.host and p == conn.port
        own? or allowed?(s, h, p)

      _ ->
        false
    end
  end

  def request_origin_allowed?(_conn, _origin), do: false

  @doc "Allowed origins as normalised `scheme://host:port` strings."
  @spec allowed_origins() :: [String.t()]
  def allowed_origins do
    configured =
      [Application.get_env(:workbench_web, :public_origin)]
      |> Kernel.++(List.wrap(Application.get_env(:workbench_web, :allowed_origins)))
      |> Enum.filter(&(is_binary(&1) and &1 != ""))
      |> Enum.map(&normalise/1)
      |> Enum.reject(&is_nil/1)

    endpoint = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint, [])
    url = Keyword.get(endpoint, :url, [])
    ports = [get_in(endpoint, [:http, :port])] |> Enum.filter(&is_integer/1)

    hosts = Enum.uniq(@loopback ++ List.wrap(url[:host]))

    derived =
      for scheme <- ["http", "https"], host <- hosts, is_binary(host), port <- ports do
        scheme <> "://" <> host <> ":" <> Integer.to_string(port)
      end

    # The configured public host over TLS is ours too: a proxy in front of it has
    # the default port. Not plain http on port 80, which anybody could serve there.
    tls = for h <- List.wrap(url[:host]), is_binary(h), h not in @loopback, do: "https://#{h}:443"

    Enum.uniq(configured ++ derived ++ tls)
  end

  @doc """
  Log a warning when the app is configured for a public host but not told its
  public origin: cookies are then not `Secure`, there is no HSTS, and an address
  other than `https://PHX_HOST` is refused.
  """
  @spec warn_if_unset() :: :ok
  def warn_if_unset do
    host = get_in(Application.get_env(:workbench_web, WorkbenchWeb.Endpoint, []), [:url, :host])

    if is_binary(host) and host not in @loopback and
         Application.get_env(:workbench_web, :public_origin) in [nil, ""] do
      require Logger

      Logger.warning(
        "PHX_HOST is #{host} but PHX_PUBLIC_ORIGIN is not set. Behind a TLS proxy, " <>
          "cookies are not Secure, HSTS is off, and only https://#{host} on port 443 " <>
          "is accepted as an origin until it is, for example PHX_PUBLIC_ORIGIN=https://#{host}"
      )
    end

    :ok
  end

  @doc """
  Origin to put in generated absolute asset URLs (the voice bookmarklet): the
  configured public origin, else the endpoint's configured host -- never the
  request's `Host` header unless it is one of our own names (issue #94).
  """
  @spec trusted_asset_origin(Plug.Conn.t()) :: String.t()
  def trusted_asset_origin(%Plug.Conn{} = conn) do
    case Application.get_env(:workbench_web, :public_origin) do
      origin when is_binary(origin) and origin != "" ->
        String.trim_trailing(origin, "/")

      _ ->
        endpoint = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint, [])
        own_host = get_in(endpoint, [:url, :host])
        trusted = Enum.uniq(@loopback ++ List.wrap(own_host))
        host = if conn.host in trusted, do: conn.host, else: own_host || "localhost"
        port = if conn.host in trusted, do: conn.port, else: get_in(endpoint, [:http, :port])
        scheme = Atom.to_string(conn.scheme)
        host = if String.contains?(host, ":"), do: "[" <> host <> "]", else: host
        port_str = if port in [nil, 80, 443], do: "", else: ":#{port}"
        scheme <> "://" <> host <> port_str
    end
  end

  defp allowed?(scheme, host, port) do
    (scheme <> "://" <> host <> ":" <> Integer.to_string(port || default_port(scheme))) in allowed_origins()
  end

  defp normalise(origin) do
    case URI.parse(String.trim_trailing(origin, "/")) do
      %URI{scheme: s, host: h, port: p} when is_binary(s) and is_binary(h) ->
        s <> "://" <> h <> ":" <> Integer.to_string(p || default_port(s))

      _ ->
        nil
    end
  end

  defp default_port("https"), do: 443
  defp default_port(_), do: 80
end
