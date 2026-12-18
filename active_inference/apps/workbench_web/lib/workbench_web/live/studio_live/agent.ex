defmodule WorkbenchWeb.StudioLive.Agent do
  @moduledoc """
  Studio S9 -- per-agent lifecycle panel.

  Shows the agent's state badge, source + spec + recipe provenance,
  and all legal transition buttons (Stop / Archive / Trash / Restore /
  Restart).  Also provides the "Open in Glass" link and a link to
  start a new run against this agent.
  """
  use WorkbenchWeb, :live_view

  alias AgentPlane.{Instance, Instances, Runtime}
  alias WorkbenchWeb.SpecCompiler
  alias WorldPlane.Worlds

  @impl true
  def mount(%{"agent_id" => agent_id}, _session, socket) do
    {:ok, assign_instance(socket, agent_id)}
  end

  # Issue #86: only the browser that created the agent may see or drive it.
  # Foreign / unowned agents are indistinguishable from missing ones.
  defp owner?(socket, agent_id),
    do: WorkbenchWeb.RunOwners.agent_owner?(agent_id, socket.assigns[:owner_id])

  defp assign_instance(socket, agent_id) do
    qwen_common = [
      qwen_page_type: :studio_agent,
      qwen_page_key: agent_id,
      qwen_page_title: "Agent · " <> agent_id
    ]

    case owner?(socket, agent_id) && Instances.get(agent_id) do
      {:ok, %Instance{} = instance} ->
        assign(
          socket,
          [
            page_title: instance.name || agent_id,
            agent_id: agent_id,
            instance: instance,
            error: nil
          ] ++ qwen_common
        )

      _ ->
        assign(
          socket,
          [
            page_title: agent_id,
            agent_id: agent_id,
            instance: nil,
            error: "Agent not found in Studio registry."
          ] ++ qwen_common
        )
    end
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{instance: nil}} = socket),
    do: {:noreply, socket}

  def handle_event(event, _params, socket)
      when event in ["stop", "archive", "trash", "restore", "restart"] do
    if owner?(socket, socket.assigns.agent_id) do
      lifecycle_event(event, socket)
    else
      {:noreply, assign_instance(socket, socket.assigns.agent_id)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp lifecycle_event("stop", socket) do
    handle_lifecycle(socket, &Runtime.stop_tracked/1)
  end

  defp lifecycle_event("archive", socket) do
    handle_lifecycle(socket, &Runtime.archive/1)
  end

  defp lifecycle_event("trash", socket) do
    handle_lifecycle(socket, &Runtime.trash/1)
  end

  defp lifecycle_event("restore", socket) do
    handle_lifecycle(socket, &Runtime.restore/1)
  end

  defp lifecycle_event("restart", socket) do
    # Recompile the bundle via SpecCompiler (keeps agent_plane free of the
    # workbench_web dep) for the world the agent was built for, so it can attach
    # to that world again (issue #184). Agents from before that was recorded
    # fall back to the smallest maze.
    with {:ok, %Instance{spec_id: spec_id, world_id: world_id}} <-
           Instances.get(socket.assigns.agent_id),
         {:ok, maze} <- fetch_world(world_id),
         {:ok, spec} <- WorldModels.AgentRegistry.fetch_spec(spec_id),
         {:ok, blanket} <- SpecCompiler.agent_blanket(spec, maze),
         {:ok, bundle, _opts} <- SpecCompiler.compile(spec, maze),
         {:ok, _instance, _pid} <-
           Runtime.restart_tracked(socket.assigns.agent_id,
             bundle: bundle,
             blanket: blanket,
             goal_idx: SpecCompiler.goal_idx(maze)
           ) do
      {:noreply, assign_instance(socket, socket.assigns.agent_id)}
    else
      {:error, reason} -> {:noreply, assign(socket, error: humanise(reason))}
      :error -> {:noreply, assign(socket, error: "Spec not found; cannot restart.")}
    end
  end

  defp handle_lifecycle(socket, fun) do
    case fun.(socket.assigns.agent_id) do
      {:ok, _instance} -> {:noreply, assign_instance(socket, socket.assigns.agent_id)}
      {:error, reason} -> {:noreply, assign(socket, error: humanise(reason))}
    end
  end

  # Agents from before the world was recorded (nil) use the smallest maze; a RECORDED
  # world that no longer exists is refused instead of silently swapping geometry (#275).
  defp fetch_world(nil), do: {:ok, Worlds.tiny_open_goal()}

  defp fetch_world(world_id) do
    case Worlds.fetch(world_id) do
      nil -> {:error, {:unknown_world, world_id}}
      maze -> {:ok, maze}
    end
  end

  defp humanise({:unknown_world, id}),
    do:
      "The world #{inspect(id)} this agent was built for no longer exists, so it cannot be restarted."

  defp humanise(:invalid_transition), do: "That transition is not legal from this state."
  defp humanise(:not_found), do: "Agent no longer tracked."
  defp humanise({:invalid_state, s}), do: "Agent is in state #{inspect(s)}."
  defp humanise(other), do: inspect(other)

  @impl true
  def render(%{instance: nil} = assigns) do
    ~H"""
    <p><.link navigate={~p"/studio"}>&larr; Studio</.link></p>
    <h1>Agent not found</h1>
    <p style="color:#fb7185;"><%= @error %></p>
    """
  end

  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/studio"}>&larr; Studio</.link></p>
    <h1><%= @instance.name || @agent_id %></h1>
    <p style="color:#9cb0d6;">
      <.state_badge state={@instance.state} />
      &middot; source: <code class="inline"><%= @instance.source %></code>
      &middot; spec: <code class="inline"><%= @instance.spec_id %></code>
      <%= if @instance.recipe_slug do %>
        &middot; recipe:
        <.link navigate={~p"/cookbook/#{@instance.recipe_slug}"}><%= @instance.recipe_slug %></.link>
      <% end %>
    </p>

    <%= if @error do %>
      <div class="card" style="border-color:#fb7185;">
        <p style="color:#fb7185;"><%= @error %></p>
      </div>
    <% end %>

    <div class="card">
      <h2>Lifecycle</h2>
      <p>
        <%= for action <- legal_actions(@instance.state) do %>
          <button phx-click={Atom.to_string(action)} class="btn">
            <%= action_label(action) %>
          </button>
        <% end %>
      </p>
    </div>

    <div class="card">
      <h2>Navigate</h2>
      <p>
        <.link navigate={~p"/studio/new?agent=#{@agent_id}"} class="btn">
          New run with this agent &rarr;
        </.link>
        <a href={"/glass/agent/" <> @agent_id} target="_blank" rel="noopener noreferrer" class="btn">
          Open in Glass &rarr;
        </a>
      </p>
    </div>

    <div class="card">
      <h2>Metadata</h2>
      <table>
        <tbody>
          <tr><th>agent_id</th><td><code class="inline"><%= @instance.agent_id %></code></td></tr>
          <tr><th>spec_id</th><td><code class="inline"><%= @instance.spec_id %></code></td></tr>
          <tr><th>world</th><td><%= @instance.world_id || "not recorded" %></td></tr>
          <tr><th>source</th><td><%= @instance.source %></td></tr>
          <tr><th>state</th><td><%= @instance.state %></td></tr>
          <tr><th>name</th><td><%= @instance.name || "-" %></td></tr>
          <tr><th>pid</th><td><code class="inline"><%= inspect(@instance.pid) %></code></td></tr>
          <tr><th>started</th><td><%= format_ts(@instance.started_at_usec) %></td></tr>
          <tr><th>updated</th><td><%= format_ts(@instance.updated_at_usec) %></td></tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :state, :atom, required: true

  defp state_badge(assigns) do
    color =
      case assigns.state do
        :live -> "#5eead4"
        :stopped -> "#9cb0d6"
        :archived -> "#fde68a"
        :trashed -> "#fb7185"
      end

    assigns = assign(assigns, :color, color)

    ~H"""
    <span style={"display:inline-block;padding:2px 8px;border-radius:4px;background:rgba(0,0,0,0.2);color:#{@color};border:1px solid #{@color};font-size:11px;font-weight:600;"}>
      <%= @state %>
    </span>
    """
  end

  defp legal_actions(:live), do: [:stop, :archive, :trash]
  defp legal_actions(:stopped), do: [:restart, :archive, :trash]
  defp legal_actions(:archived), do: [:restore, :trash]
  defp legal_actions(:trashed), do: [:restore]

  defp action_label(:stop), do: "Stop"
  defp action_label(:archive), do: "Archive"
  defp action_label(:trash), do: "Trash"
  defp action_label(:restore), do: "Restore (→ stopped)"
  defp action_label(:restart), do: "Restart (→ live)"

  defp format_ts(nil), do: "-"

  defp format_ts(usec) do
    DateTime.from_unix!(div(usec, 1000), :millisecond) |> DateTime.to_string()
  end
end
