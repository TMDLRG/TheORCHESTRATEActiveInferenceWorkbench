defmodule WorkbenchWeb.ClientIp do
  @moduledoc """
  The address a request came from, as a key for rate limits (issue #230).

  It is the TCP peer. Headers such as `X-Forwarded-For` are written by the client,
  so they are ignored unless `PHX_CLIENT_IP_HEADER` names the one that the proxy in
  front of the app always overwrites (for example `cf-connecting-ip`). Without it,
  everybody behind a proxy shares one limit.

  IPv6 clients usually own a whole /64, so that is what counts as one client.
  """

  @doc "Rate-limit key for the client of `conn`."
  @spec key(Plug.Conn.t()) :: String.t()
  def key(%Plug.Conn{} = conn) do
    conn |> address() |> group()
  end

  defp address(conn) do
    with name when is_binary(name) and name != "" <-
           Application.get_env(:workbench_web, :client_ip_header),
         [value] <- Plug.Conn.get_req_header(conn, String.downcase(name)),
         {:ok, ip} <- value |> String.trim() |> String.to_charlist() |> :inet.parse_address() do
      ip
    else
      _ -> conn.remote_ip
    end
  end

  # ::ffff:a.b.c.d is an IPv4 client on a dual-stack listener.
  defp group({0, 0, 0, 0, 0, 0xFFFF, _, _} = ip),
    do: ip |> :inet.ipv4_mapped_ipv6_address() |> group()

  defp group({a, b, c, d, _, _, _, _}), do: "#{:inet.ntoa({a, b, c, d, 0, 0, 0, 0})}/64"
  defp group(ip), do: ip |> :inet.ntoa() |> to_string()
end
