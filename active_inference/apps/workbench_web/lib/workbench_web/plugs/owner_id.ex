defmodule WorkbenchWeb.Plugs.OwnerId do
  @moduledoc """
  Gives every browser a random, signed-cookie `owner_id` (issue #43).

  Studio runs are claimed by this id at creation (`WorkbenchWeb.RunOwners`), so
  only the browser that started a run can drive, stop or archive it. The id is
  also exposed as `conn.assigns.owner_id` for the layout, and reaches
  LiveViews through the session (see `WorkbenchWeb.OwnerHook`).
  """
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case get_session(conn, "owner_id") do
      id when is_binary(id) and byte_size(id) >= 16 ->
        assign(conn, :owner_id, id)

      _ ->
        id = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

        conn
        |> put_session("owner_id", id)
        |> assign(:owner_id, id)
    end
  end
end
