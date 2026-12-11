defmodule WorkbenchWeb.OwnerHook do
  @moduledoc """
  LiveView `on_mount` hook: exposes the browser's `owner_id` (set by
  `WorkbenchWeb.Plugs.OwnerId`) as `socket.assigns.owner_id` (issue #43).
  """
  import Phoenix.Component, only: [assign: 3]

  @doc "Assigns `owner_id` from the session (nil when the browser has none)."
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:default, _params, session, socket) do
    {:cont, assign(socket, :owner_id, Map.get(session, "owner_id"))}
  end
end
