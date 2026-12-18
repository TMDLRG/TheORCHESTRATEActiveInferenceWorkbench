defmodule WorkbenchWeb.Plugs.ApiGuard do
  @moduledoc """
  Guard for the cost-bearing JSON endpoints (`/api/uber-help`, `/speech/speak`, and
  the narration job API `/speech/submit`, `/speech/audio/:job_id`,
  `/speech/stop/:job_id`) -- issues #88, #93, #100, #163.

  These routes sit outside the CSRF-protected `:browser` pipeline (the page's
  JS calls them with `fetch`), so this plug supplies the equivalent checks:

    1. **Exactly one `Content-Type: application/json`** (no `jsonx`, no
       suffixes, no duplicate headers). A cross-site HTML form can only send
       form encodings, and a cross-origin JSON fetch needs a CORS preflight we
       never grant.
    2. **Origin**: when the browser sends an `Origin` header it must be this
       app's own origin (scheme + host + port) or an allowed one; see
       `WorkbenchWeb.Origin`.
    3. **Session**: the request must carry the signed `owner_id` cookie that a
       normal page load sets (`WorkbenchWeb.Plugs.OwnerId`). Drive-by clients
       with no session get `401`. The id is exposed as `conn.assigns.owner_id`.
  """
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    with :ok <- check_content_type(conn),
         :ok <- check_origin(conn),
         {:ok, owner_id} <- fetch_owner(conn) do
      assign(conn, :owner_id, owner_id)
    else
      {:error, status, message} -> reject(conn, status, message)
    end
  end

  defp check_content_type(conn) do
    case get_req_header(conn, "content-type") do
      [value] ->
        case Plug.Conn.Utils.media_type(value) do
          {:ok, "application", "json", _params} -> :ok
          _ -> {:error, 415, "content-type must be application/json"}
        end

      _ ->
        {:error, 415, "content-type must be application/json"}
    end
  end

  defp check_origin(conn) do
    case get_req_header(conn, "origin") do
      [] ->
        :ok

      [origin] ->
        if WorkbenchWeb.Origin.request_origin_allowed?(conn, origin), do: :ok, else: forbidden()

      _ ->
        forbidden()
    end
  end

  defp forbidden, do: {:error, 403, "cross-origin request refused"}

  defp fetch_owner(conn) do
    case get_session(conn, "owner_id") do
      id when is_binary(id) and byte_size(id) >= 16 -> {:ok, id}
      _ -> {:error, 401, "no session: load a page of this app first"}
    end
  end

  defp reject(conn, status, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{error: message}))
    |> halt()
  end
end
