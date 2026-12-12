defmodule WorkbenchWeb.Qwen.Hook do
  @moduledoc """
  LiveView `on_mount` that keeps the Qwen drawer page-aware on every route.

  Attached once in `WorkbenchWeb.live_view/0`; no per-LV wiring required
  (other than the 1–3 `assign(:qwen_page_type, ...)` lines each LV sets in
  its `mount/3` or `handle_params/3`). Pages without those lines get the type in
  `@view_types`. A page whose context changes without navigation (a run started
  or stopped) calls `refresh/1`.

  On every `handle_params`, this module pushes a `qwen:page` event to the
  client carrying the current `page_type`, `page_key`, `page_title`, `route`,
  learning `path`, optional session-scoped `seed`, and the per-page-type
  `preset_chips`. The `QwenDrawer` JS hook writes those into `dataset` and
  re-renders the chip row, so the drawer always reflects the LV the learner
  is currently on — even across `live_patch`.
  """

  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 2, assign_new: 3]

  alias WorkbenchWeb.Qwen.{PageContext, Presets}

  # Issue #174: routed pages that do not describe themselves.
  @view_types %{
    WorkbenchWeb.GlassLive.Signal => {:glass, nil},
    WorkbenchWeb.MeadowLive.Index => {:labs_run, "meadow"},
    WorkbenchWeb.BirdsongCallResponseLive.Index => {:labs_run, "birdsong"}
  }

  defp view_type(view) do
    case {@view_types[view], Module.split(view)} do
      {{_, _} = known, _} -> known
      {nil, ["WorkbenchWeb", "GuideLive", "Technical" | _]} -> {:guide, "technical"}
      _ -> {:unknown, nil}
    end
  end

  @doc "on_mount entry — default fallback assigns + handle_params hook."
  def on_mount(:default, _params, _session, socket) do
    socket =
      socket
      |> assign_new(:qwen_page_type, fn -> elem(view_type(socket.view), 0) end)
      |> assign_new(:qwen_page_key, fn -> elem(view_type(socket.view), 1) end)
      |> assign_new(:qwen_page_title, fn -> nil end)
      |> assign_new(:qwen_seed, fn -> nil end)
      |> assign_new(:learning_path, fn -> "real" end)

    {:cont, attach_hook(socket, :qwen_page_push, :handle_params, &push_page/3)}
  end

  # ----- handle_params hook -----------------------------------------------

  defp push_page(_params, uri, socket) do
    route =
      case URI.parse(uri || "") do
        %URI{path: p} when is_binary(p) -> p
        _ -> ""
      end

    {:cont, socket |> assign(qwen_route: route) |> refresh()}
  end

  @doc "Send the page's current context to the drawer."
  @spec refresh(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def refresh(socket) do
    route = socket.assigns[:qwen_route] || ""
    session_id = socket.assigns[:session_id]
    page_type = socket.assigns[:qwen_page_type] || :unknown
    page_key = socket.assigns[:qwen_page_key]

    page_title =
      socket.assigns[:qwen_page_title] ||
        socket.assigns[:page_title]

    path = socket.assigns[:learning_path] || "real"
    seed = socket.assigns[:qwen_seed]

    pseudo_packet = %{
      page_type: page_type,
      page_key: page_key,
      route: route,
      page_title: page_title,
      path: to_string(path),
      path_tier: PageContext.path_tier(to_string(path)),
      episode: session_id
    }

    chips = Presets.chips_for(pseudo_packet)

    payload = %{
      page_type: Atom.to_string(page_type),
      page_key: page_key,
      session_id: session_id,
      route: route,
      page_title: page_title,
      path: to_string(path),
      seed: seed,
      chips: chips
    }

    push_event(socket, "qwen:page", payload)
  end
end
