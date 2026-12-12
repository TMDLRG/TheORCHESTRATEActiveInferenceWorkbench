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
      port the endpoint listens on (and the configured URL port).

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
    listen = get_in(endpoint, [:http, :port])

    hosts = Enum.uniq(@loopback ++ List.wrap(url[:host]))
    ports = [listen, url[:port]] |> Enum.filter(&is_integer/1) |> Enum.uniq()

    derived =
      for scheme <- ["http", "https"], host <- hosts, is_binary(host), port <- ports do
        scheme <> "://" <> host <> ":" <> Integer.to_string(port)
      end

    # Behind a TLS terminator (Cloudflare, nginx, a load balancer) browsers send
    # `Origin: https://PHX_HOST` with the default port while Phoenix listens on
    # 4000, so the configured public host is also trusted on 80/443 (#232). Only
    # the configured host, never an arbitrary request Host.
    default_port_origins =
      for host <- List.wrap(url[:host]), is_binary(host), host not in @loopback do
        ["http://" <> host <> ":80", "https://" <> host <> ":443"]
      end
      |> List.flatten()

    derived = derived ++ default_port_origins

    Enum.uniq(configured ++ derived)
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
