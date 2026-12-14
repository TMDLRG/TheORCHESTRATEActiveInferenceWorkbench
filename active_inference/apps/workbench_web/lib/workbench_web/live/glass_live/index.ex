defmodule WorkbenchWeb.GlassLive.Index do
  @moduledoc """
  Plan §6 — Glass Engine landing page.

  Two tables:
  - Live agents (from `AgentRegistry.list_live_agents/0`): currently
    running `Jido.AgentServer` processes, joinable to the Spec that
    produced them.
  - Historic agents (scanned from `WorldModels.EventLog`): every agent
    the system has *ever* seen. Survives BEAM restarts because events
    are Mnesia `disc_copies`.

  The log and the specs table are read at mount only. Bus events then update the
  two lists in place, at most every 500 ms (issues #70, #185), and both lists are
  shown a page at a time.
  """
  use WorkbenchWeb, :live_view

  alias WorldModels.{AgentRegistry, EventLog}

  @page 50
  @flush_ms 500

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: WorldModels.Bus.subscribe_global()

    {:ok,
     socket
     |> assign(
       qwen_page_type: :glass,
       qwen_page_key: nil,
       qwen_page_title: "Glass Engine"
     )
     |> assign(
       page_title: "Glass Engine",
       flush_timer: nil,
       specs_stale?: false,
       # Scanned once, in the connected LiveView, not also for the static render (#336).
       seen: if(connected?(socket), do: load_seen(), else: %{}),
       historic_limit: @page,
       specs_limit: @page
     )
     |> load_specs()
     |> load_agents()}
  end

  @impl true
  def handle_info({:world_event, e}, socket) do
    timer = socket.assigns.flush_timer || Process.send_after(self(), :flush, @flush_ms)

    {:noreply,
     assign(socket,
       flush_timer: timer,
       seen: see(socket.assigns.seen, e),
       specs_stale?: socket.assigns.specs_stale? or e.type == "spec.saved"
     )}
  end

  def handle_info(:flush, socket) do
    socket = if socket.assigns.specs_stale?, do: load_specs(socket), else: socket
    {:noreply, socket |> assign(flush_timer: nil, specs_stale?: false) |> load_agents()}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("more_historic", _, socket) do
    {:noreply,
     socket |> assign(historic_limit: socket.assigns.historic_limit + @page) |> load_agents()}
  end

  def handle_event("more_specs", _, socket) do
    {:noreply, socket |> assign(specs_limit: socket.assigns.specs_limit + @page) |> load_specs()}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # agent_id => {spec_id, last_ts}: every agent in the log, however old. (A
  # 500-event window used to hide everyone but the busiest agent.)
  defp load_seen, do: Map.new(EventLog.agents_seen(), fn {aid, sid, ts} -> {aid, {sid, ts}} end)

  defp see(seen, e) do
    case Map.get(e.provenance, :agent_id) do
      nil ->
        seen

      aid ->
        sid = Map.get(e.provenance, :spec_id)
        Map.update(seen, aid, {sid, e.ts_usec}, fn {old, _} -> {sid || old, e.ts_usec} end)
    end
  end

  defp load_agents(socket) do
    live = AgentRegistry.list_live_agents()
    live_ids = MapSet.new(live, fn {aid, _} -> aid end)

    historic =
      socket.assigns.seen
      |> Enum.reject(fn {aid, _} -> MapSet.member?(live_ids, aid) end)
      |> Enum.sort_by(fn {_, {_, ts}} -> ts end, :desc)

    assign(socket,
      live_agents: live,
      historic_count: length(historic),
      historic_agents:
        historic
        |> Enum.take(socket.assigns.historic_limit)
        |> Enum.map(fn {aid, {sid, ts}} -> {aid, sid, ts} end)
    )
  end

  defp load_specs(socket) do
    specs = AgentRegistry.list_specs()

    shown =
      specs
      |> Enum.sort_by(&created_usec/1, :desc)
      |> Enum.take(socket.assigns.specs_limit)
      |> Enum.map(&Map.take(&1, [:id, :archetype_id, :family_id, :hash]))

    assign(socket, specs: shown, specs_count: length(specs))
  end

  defp created_usec(%{created_at: %DateTime{} = at}), do: DateTime.to_unix(at, :microsecond)
  defp created_usec(_), do: 0

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Glass Engine</h1>
    <p style="color:#9cb0d6;">
      Every live event resolves back to a Spec, a Family, and the book equations
      that produced it. Start from a running agent, a historic run, or a registered
      composition.
    </p>

    <div class="grid-2">
      <div>
        <div class="card">
          <h2>Live agents (<%= length(@live_agents) %>)</h2>
          <%= if @live_agents == [] do %>
            <p style="color:#9cb0d6;">No supervised agents running right now.</p>
          <% else %>
            <table>
              <thead><tr><th>agent_id</th><th>spec_id</th><th></th></tr></thead>
              <tbody>
                <%= for {agent_id, spec_id} <- @live_agents do %>
                  <tr>
                    <td class="mono"><%= agent_id %></td>
                    <td class="mono"><%= spec_id %></td>
                    <td>
                      <.link class="btn" navigate={~p"/glass/agent/#{agent_id}"}>inspect</.link>
                    </td>
                  </tr>
                <% end %>
              </tbody>
            </table>
          <% end %>
        </div>

        <div class="card">
          <h2>Historic agents (<%= @historic_count %>)</h2>
          <p style="color:#9cb0d6; font-size: 12px;">
            From the event log (Mnesia disc_copies). Includes agents whose
            BEAM process has exited.
          </p>
          <%= if @historic_agents == [] do %>
            <p style="color:#9cb0d6;">No historic runs recorded.</p>
          <% else %>
            <table>
              <thead><tr><th>agent_id</th><th>spec_id</th><th>last seen</th><th></th></tr></thead>
              <tbody>
                <%= for {agent_id, spec_id, ts} <- @historic_agents do %>
                  <tr>
                    <td class="mono"><%= agent_id %></td>
                    <td class="mono"><%= spec_id || "—" %></td>
                    <td class="mono"><%= ts %></td>
                    <td>
                      <.link class="btn" navigate={~p"/glass/agent/#{agent_id}"}>trace</.link>
                    </td>
                  </tr>
                <% end %>
              </tbody>
            </table>
            <button :if={@historic_count > length(@historic_agents)} class="btn" phx-click="more_historic">
              Show more (<%= @historic_count - length(@historic_agents) %> older)
            </button>
          <% end %>
        </div>
      </div>

      <div>
        <div class="card">
          <h2>Registered specs (<%= @specs_count %>)</h2>
          <%= if @specs == [] do %>
            <p style="color:#9cb0d6;">No specs registered yet.</p>
          <% else %>
            <table>
              <thead><tr><th>id</th><th>archetype</th><th>family</th><th>hash</th></tr></thead>
              <tbody>
                <%= for s <- @specs do %>
                  <tr>
                    <td class="mono"><%= s.id %></td>
                    <td class="mono"><%= s.archetype_id %></td>
                    <td><%= s.family_id %></td>
                    <td class="mono"><%= String.slice(s.hash, 0, 10) %>…</td>
                  </tr>
                <% end %>
              </tbody>
            </table>
            <button :if={@specs_count > length(@specs)} class="btn" phx-click="more_specs">
              Show more (<%= @specs_count - length(@specs) %> older)
            </button>
          <% end %>
        </div>
      </div>
    </div>
    """
  end
end
