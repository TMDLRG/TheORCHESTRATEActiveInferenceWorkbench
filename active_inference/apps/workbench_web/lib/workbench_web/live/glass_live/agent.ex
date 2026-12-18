defmodule WorkbenchWeb.GlassLive.Agent do
  @moduledoc """
  Plan §6 + §12 Phase 8 — per-agent Glass Engine view.

  Six panels:
  1. Live agent row (from AgentRegistry).
  2. Spec (resolved via live row or via fallback from the newest recorded event).
  3. AgentServer state snapshot (from Jido.AgentServer.state/1 if alive).
  4. Signal river (most recent first, filterable by equation_id / type).
  5. Provenance trace (follow signal → agent → bundle → spec → family → equations).
  6. Timeline scrub (slider over ts_usec; renders the reconstructed state
     at that instant via `EventLog.snapshot_at/2`).

  The log is read once, at mount, into a bounded `GlassLive.History`. New events
  on `events:agent:<id>` are collected and folded in every 200 ms; the live
  AgentServer is asked for its state in the background, so a busy agent can
  never stall or crash the page.

  ## Whose agent (issues #43, #86, #145)

  Only the agent's owner sees this page: the browser whose `owner_id` claimed
  the agent in `WorkbenchWeb.RunOwners` (the Studio rule). Anyone else, and
  everyone for a logged agent with no recorded owner (one run before ownership
  was recorded, for example), gets "Agent not found", exactly as for an id
  that does not exist: nothing of the agent is read, subscribed to or shown.
  """
  use WorkbenchWeb, :live_view

  alias AgentPlane.Runtime
  alias WorldModels.{AgentRegistry, Bus}
  alias WorkbenchWeb.GlassLive.History
  alias WorkbenchWeb.RunOwners

  @flush_ms 200
  # How long the first render waits for a live agent before showing the
  # reconstructed state instead.
  @first_state_ms 500

  @impl true
  def mount(%{"agent_id" => agent_id}, _session, socket) do
    qwen = [
      qwen_page_type: :glass_agent,
      qwen_page_key: agent_id,
      qwen_page_title: "Glass · " <> agent_id
    ]

    # A foreign or unowned agent is indistinguishable from a missing one (#86).
    if RunOwners.agent_owner?(agent_id, socket.assigns[:owner_id]) do
      {:ok, mount_owned(assign(socket, qwen), agent_id)}
    else
      {:ok,
       assign(
         socket,
         [
           page_title: "Agent not found",
           agent_id: agent_id,
           authorized?: false,
           error: "Agent not found in Glass."
         ] ++ qwen
       )}
    end
  end

  defp mount_owned(socket, agent_id) do
    if connected?(socket) do
      Bus.subscribe_agent(agent_id)
    end

    socket
    |> assign(
      page_title: "Glass · #{agent_id}",
      agent_id: agent_id,
      authorized?: true,
      filter_equation: nil,
      filter_type: nil,
      scrub_ts: nil,
      scrub_state: nil,
      pending: [],
      flush_timer: nil,
      # The static (HTTP) render would read the whole history a second time: load it
      # once, in the connected LiveView (issue #336).
      history: if(connected?(socket), do: History.load(agent_id), else: %History{}),
      srv_state: fetch_state(agent_id, @first_state_ms)
    )
    |> resolve_spec()
    |> load_river()
  end

  @impl true
  def handle_info(_msg, %{assigns: %{authorized?: false}} = socket), do: {:noreply, socket}

  def handle_info({:world_event, event}, socket) do
    timer = socket.assigns.flush_timer || Process.send_after(self(), :flush, @flush_ms)
    {:noreply, assign(socket, pending: [event | socket.assigns.pending], flush_timer: timer)}
  end

  def handle_info(:flush, socket) do
    %{pending: pending, history: history, filter_type: type, filter_equation: eq} =
      socket.assigns

    events = Enum.reverse(pending)
    agent_id = socket.assigns.agent_id

    {:noreply,
     socket
     |> assign(
       pending: [],
       flush_timer: nil,
       history: History.add(history, events),
       visible_events: History.extend_river(socket.assigns.visible_events, events, type, eq)
     )
     |> resolve_spec()
     |> start_async(:srv_state, fn -> fetch_state(agent_id, 5_000) end)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:srv_state, {:ok, state}, socket),
    do: {:noreply, assign(socket, srv_state: state)}

  def handle_async(:srv_state, _exit, socket), do: {:noreply, socket}

  @impl true
  def handle_event(_event, _params, %{assigns: %{authorized?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("filter_equation", %{"equation_id" => eq}, socket) do
    {:noreply, socket |> assign(filter_equation: presence(eq)) |> load_river()}
  end

  def handle_event("filter_type", %{"type" => t}, socket) do
    {:noreply, socket |> assign(filter_type: presence(t)) |> load_river()}
  end

  def handle_event("scrub", %{"ts" => ts_str}, socket) when is_binary(ts_str) do
    with {ts, _} <- Integer.parse(ts_str),
         # The browser reports one position twice (input + change).
         true <- ts != socket.assigns.scrub_ts do
      {:noreply,
       assign(socket, scrub_ts: ts, scrub_state: History.at(socket.assigns.agent_id, ts))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("scrub_reset", _, socket) do
    {:noreply, assign(socket, scrub_ts: nil, scrub_state: nil)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  # -- Data loading ---------------------------------------------------------

  defp presence(""), do: nil
  defp presence(v) when is_binary(v), do: v
  defp presence(_), do: nil

  defp load_river(socket) do
    %{history: h, agent_id: id, filter_type: type, filter_equation: eq} = socket.assigns
    assign(socket, visible_events: History.river(h, id, type, eq))
  end

  defp resolve_spec(socket) do
    live_row =
      case AgentRegistry.fetch_live(socket.assigns.agent_id) do
        {:ok, row} -> row
        :error -> nil
      end

    spec_id = (live_row && live_row.spec_id) || socket.assigns.history.last_spec_id
    known = socket.assigns[:spec]

    spec =
      if known && known.id == spec_id do
        known
      else
        case spec_id && AgentRegistry.fetch_spec(spec_id) do
          {:ok, s} -> s
          _ -> nil
        end
      end

    assign(socket, live_row: live_row, spec: spec)
  end

  # Only what the page shows: the full AgentServer state carries the bundle
  # (megabytes). `nil` when the agent is gone or does not answer in time.
  defp fetch_state(agent_id, timeout) do
    task =
      Task.async(fn ->
        try do
          case Runtime.state(agent_id) do
            {:ok, %{agent: %{state: s}}} ->
              [:policy_posterior, :last_f, :last_f_exact, :last_g, :marginal_state_belief]
              |> Map.new(fn k ->
                # One more than is shown, so the ellipsis is still right.
                {k, s |> Map.get(k) |> List.wrap() |> Enum.take(6)}
              end)
              |> Map.merge(%{t: s.t, last_action: s.last_action})

            _ ->
              nil
          end
        catch
          :exit, _ -> nil
        end
      end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, state} -> state
      _ -> nil
    end
  end

  # -- Render ---------------------------------------------------------------

  @impl true
  def render(%{authorized?: false} = assigns) do
    ~H"""
    <p><.link navigate={~p"/glass"}>&larr; Glass</.link></p>
    <h1>Agent not found</h1>
    <p style="color:#fb7185;"><%= @error %></p>
    <p style="color:#9cb0d6;">
      Glass shows only the agents this browser started. Another browser's agent, or a
      logged agent with no recorded owner, is not shown to anyone else.
    </p>
    """
  end

  def render(assigns) do
    ~H"""
    <h1>Glass &middot; <span class="mono"><%= @agent_id %></span></h1>
    <p style="color:#9cb0d6;">
      Trace any signal to the book equation that produced it and back to the
      builder spec that hydrated the agent.
    </p>

    <%= if tracked_in_studio?(@agent_id) do %>
      <div class="card" style="border-color:#b3863a;background:#1a1612;">
        <p>
          This agent is tracked in Studio.  Manage its lifecycle (stop / archive / trash)
          or attach it to a world.
        </p>
        <p>
          <.link navigate={~p"/studio/agents/#{@agent_id}"} class="btn primary"
                 style="background:#b3863a;border-color:#b3863a;color:#1b1410;">
            Open in Studio &rarr;
          </.link>
          <.link navigate={~p"/studio/new?agent=#{@agent_id}"} class="btn">
            Attach to a world &rarr;
          </.link>
        </p>
      </div>
    <% end %>

    <div class="grid-2">
      <div>
        <.live_row live={@live_row} />
        <.spec_card spec={@spec} />
        <.state_tree
          srv_state={@srv_state}
          scrub_state={@scrub_state}
          latest_state={latest_state(@history)} />
        <.provenance_trace sample={@history.first_action} spec={@spec} />
      </div>

      <div>
        <.signal_river
          visible_events={@visible_events}
          total={@history.count}
          by_type={@history.by_type}
          by_equation={@history.by_equation}
          filter_type={@filter_type}
          filter_equation={@filter_equation}
          agent_id={@agent_id} />

        <.timeline
          ts_range={@history.first_ts && {@history.first_ts, @history.last_ts}}
          scrub_ts={@scrub_ts}
          scrub_state={@scrub_state} />
      </div>
    </div>
    """
  end

  # State rebuilt from the log, for when the AgentServer is gone (the Episode
  # ran in :pure mode, or the BEAM was restarted).
  defp latest_state(%History{count: 0}), do: nil
  defp latest_state(%History{} = h), do: %{state: h.state, count: h.count}

  # -- Sub-components -------------------------------------------------------

  attr :live, :any, required: true

  defp live_row(assigns) do
    ~H"""
    <div class="card">
      <h2>Live agent</h2>
      <%= if @live do %>
        <p>spec_id: <code class="inline"><%= @live.spec_id %></code></p>
        <p>pid: <code class="inline"><%= inspect(@live.pid) %></code></p>
        <p>started_at_usec: <code class="inline"><%= @live.started_at_usec %></code></p>
      <% else %>
        <p style="color:#9cb0d6;">
          Agent not in live registry (process stopped or BEAM restarted).
          History below is reconstructed from the durable event log.
        </p>
      <% end %>
    </div>
    """
  end

  attr :spec, :any, required: true

  defp spec_card(assigns) do
    ~H"""
    <div class="card">
      <h2>Spec</h2>
      <%= if @spec do %>
        <p>id: <code class="inline"><%= @spec.id %></code></p>
        <p>archetype: <code class="inline"><%= @spec.archetype_id %></code></p>
        <p>family: <code class="inline"><%= @spec.family_id %></code></p>
        <p>hash: <code class="inline"><%= String.slice(@spec.hash, 0, 16) %>…</code></p>
        <p><strong>primary_equation_ids</strong></p>
        <ul>
          <%= for eq_id <- @spec.primary_equation_ids do %>
            <li>
              <code class="inline"><%= eq_id %></code>
              <.link navigate={~p"/equations/#{eq_id}"}>&rarr;</.link>
            </li>
          <% end %>
        </ul>
      <% else %>
        <p style="color:#9cb0d6;">No spec resolvable for this agent.</p>
      <% end %>
    </div>
    """
  end

  attr :srv_state, :any, required: true
  attr :scrub_state, :any, required: true
  attr :latest_state, :any, required: true

  defp state_tree(assigns) do
    ~H"""
    <div class="card">
      <h2>Agent state tree</h2>
      <%= cond do %>
        <% @scrub_state -> %>
          <p style="color:#ffd59e; font-size:12px;">
            [scrubbed] replay from event log — events ≤ scrub_ts
          </p>
          <.reconstructed_state_dl snap={@scrub_state} />

        <% @srv_state -> %>
          <p style="color:#9cb0d6; font-size:12px;">
            [live] Jido.AgentServer.state/1
          </p>
          <% s = @srv_state %>
          <dl class="state-dl">
            <dt class="mono">t</dt>
            <dd class="mono"><%= s.t %></dd>
            <dt class="mono">last_action</dt>
            <dd class="mono"><%= inspect(s.last_action) %></dd>
            <dt class="mono">policy_posterior (first 5)</dt>
            <dd class="mono"><%= format_list(s.policy_posterior, 5) %></dd>
            <dt class="mono">last_f (first 5 — F vector, floored)</dt>
            <dd class="mono"><%= format_list(s.last_f, 5) %></dd>
            <%= if WorkbenchWeb.Components.FreeEnergy.exact?(s.last_f, s.last_f_exact) do %>
              <dt class="mono">last_f_exact (first 5 — F, exact)</dt>
              <dd class="mono"><%= format_list(s.last_f_exact, 5) %></dd>
            <% end %>
            <dt class="mono">last_g (first 5 — G vector)</dt>
            <dd class="mono"><%= format_list(s.last_g, 5) %></dd>
            <dt class="mono">marginal_state_belief (first 5 — beliefs)</dt>
            <dd class="mono"><%= format_list(s.marginal_state_belief, 5) %></dd>
          </dl>

        <% @latest_state -> %>
          <p style="color:#9cb0d6; font-size:12px;">
            [reconstructed] no live AgentServer — state rebuilt by
            folding the event log (latest planned/action event).
          </p>
          <.reconstructed_state_dl snap={@latest_state} />

        <% true -> %>
          <p style="color:#9cb0d6;">
            No events, no live agent, nothing to show.
          </p>
      <% end %>
    </div>
    """
  end

  attr :snap, :any, required: true

  defp reconstructed_state_dl(assigns) do
    ~H"""
    <dl class="state-dl">
      <dt class="mono">t</dt>
      <dd class="mono"><%= Map.get(@snap.state, :t, "—") %></dd>
      <dt class="mono">chosen_action</dt>
      <dd class="mono"><%= inspect(Map.get(@snap.state, :chosen_action)) %></dd>
      <dt class="mono">last_f (F vector, floored, first 5)</dt>
      <dd class="mono"><%= format_list(Map.get(@snap.state, :f, []), 5) %></dd>
      <dt class="mono">last_g (G vector, first 5)</dt>
      <dd class="mono"><%= format_list(Map.get(@snap.state, :g, []), 5) %></dd>
      <dt class="mono">policy_posterior (first 5)</dt>
      <dd class="mono"><%= format_list(Map.get(@snap.state, :policy_posterior, []), 5) %></dd>
      <dt class="mono">marginal_state_belief (first 5 — beliefs)</dt>
      <dd class="mono"><%= beliefs(@snap.state) %></dd>
      <dt class="mono">best_policy_index</dt>
      <dd class="mono"><%= inspect(Map.get(@snap.state, :best_policy_index)) %></dd>
    </dl>
    <p style="color:#9cb0d6; font-size:12px;">
      (<%= @snap.count %> events in window)
    </p>
    """
  end

  attr :sample, :any, required: true
  attr :spec, :any, required: true

  defp provenance_trace(assigns) do
    ~H"""
    <div class="card">
      <h2>Provenance trace</h2>
      <p style="color:#9cb0d6; font-size: 12px;">
        Pick any action event → follow agent_id → bundle_id → spec_id →
        family_id → primary_equation_ids. Every hop is server-verified.
      </p>
      <%= case @sample do %>
        <% nil -> %>
          <p style="color:#9cb0d6;">No action events recorded for this agent.</p>
        <% sample -> %>
          <ol>
            <li>event: <code class="inline"><%= sample.id %></code>
              (<%= sample.type %>)</li>
            <li>agent_id:
              <code class="inline"><%= Map.get(sample.provenance, :agent_id) || "—" %></code></li>
            <li>bundle_id:
              <code class="inline"><%= Map.get(sample.provenance, :bundle_id) || "—" %></code></li>
            <li>spec_id:
              <code class="inline"><%= Map.get(sample.provenance, :spec_id) || "—" %></code></li>
            <li>family_id:
              <code class="inline"><%= Map.get(sample.provenance, :family_id) || "—" %></code></li>
            <li>equation_id:
              <% eq = Map.get(sample.provenance, :equation_id) %>
              <code class="inline"><%= eq || "—" %></code>
              <%= if eq do %>
                <.link navigate={~p"/equations/#{eq}"}>open</.link>
              <% end %>
            </li>
          </ol>
          <%= if @spec do %>
            <p style="font-size:12px;color:#9cb0d6;">
              ✓ spec hash <code class="inline"><%= String.slice(@spec.hash, 0, 10) %>…</code>
              resolves the composition.
            </p>
          <% end %>
      <% end %>
    </div>
    """
  end

  attr :visible_events, :list, required: true
  attr :total, :integer, required: true
  attr :by_type, :map, required: true
  attr :by_equation, :map, required: true
  attr :filter_type, :any, required: true
  attr :filter_equation, :any, required: true
  attr :agent_id, :any, required: true

  defp signal_river(assigns) do
    ~H"""
    <div class="card">
      <h2>Signal river</h2>
      <p style="color:#9cb0d6;font-size:12px;">
        Newest <%= length(@visible_events) %> matching events of <%= @total %> recorded.
      </p>
      <div class="river-filters">
        <form id="glass-agent-filter-type" phx-change="filter_type">
          <label>type</label>
          <select name="type">
            <option value="">(all)</option>
            <%= for {t, _} <- Enum.sort(@by_type) do %>
              <option value={t} selected={@filter_type == t}><%= t %></option>
            <% end %>
          </select>
        </form>
        <form id="glass-agent-filter-equation" phx-change="filter_equation">
          <label>equation</label>
          <select name="equation_id">
            <option value="">(all)</option>
            <%= for {eq, _} <- Enum.sort(@by_equation) do %>
              <option value={eq} selected={@filter_equation == eq}><%= eq %></option>
            <% end %>
          </select>
        </form>
      </div>
      <%= if @visible_events == [] do %>
        <p style="color:#9cb0d6;">No events match the current filters.</p>
      <% else %>
        <table>
          <thead>
            <tr><th>ts</th><th>type</th><th>equation</th><th></th></tr>
          </thead>
          <tbody>
            <%= for e <- @visible_events do %>
              <tr>
                <td class="mono"><%= e.ts_usec %></td>
                <td class="mono"><%= e.type %></td>
                <td class="mono"><%= Map.get(e.provenance, :equation_id) || "—" %></td>
                <td>
                  <.link class="btn" navigate={~p"/glass/signal/#{e.id}"}>open</.link>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      <% end %>
    </div>
    """
  end

  attr :ts_range, :any, required: true
  attr :scrub_ts, :any, required: true
  attr :scrub_state, :any, required: true

  defp timeline(assigns) do
    ~H"""
    <div class="card">
      <h2>Timeline scrub</h2>
      <%= case @ts_range do %>
        <% nil -> %>
          <p style="color:#9cb0d6;">No events recorded; nothing to scrub.</p>
        <% {from_ts, to_ts} -> %>
          <form id="glass-agent-scrub" phx-change="scrub">
            <label>
              ts (<%= from_ts %> → <%= to_ts %>)
              <%= if @scrub_ts do %>
                — scrubbed to <code class="inline"><%= @scrub_ts %></code>
              <% end %>
            </label>
            <input type="range"
                   name="ts"
                   min={from_ts}
                   max={to_ts}
                   step="1"
                   phx-debounce="150"
                   value={@scrub_ts || to_ts}
                   style="width:100%;" />
          </form>
          <button class="btn" phx-click="scrub_reset">reset to live</button>
          <%= if @scrub_state do %>
            <p style="color:#9cb0d6; font-size: 12px;">
              Scrubbing to ts <code class="inline"><%= @scrub_ts %></code> replays
              <strong><%= @scrub_state.count %></strong> events.
            </p>
          <% end %>
      <% end %>
    </div>

    <style>
      .state-dl dt { color:#ffd59e; font-size: 12px; margin-top: 6px; }
      .state-dl dd { margin: 0 0 0 12px; }
      .river-filters { display:flex; gap: 12px; margin-bottom: 8px; }
      .river-filters form { display:inline-flex; flex-direction: column; }
    </style>
    """
  end

  defp format_list(list, n) when is_list(list) do
    head = Enum.take(list, n)

    head
    |> Enum.map(fn
      v when is_float(v) -> :erlang.float_to_binary(v, decimals: 4)
      v -> inspect(v)
    end)
    |> Enum.join(", ")
    |> then(&"[#{&1}#{if length(list) > n, do: ", …", else: ""}]")
  end

  defp format_list(_, _), do: "—"

  # Issue #331: show the belief vector the log actually carries (folded from
  # `agent.perceived`); say so only when it does not.
  defp beliefs(state) do
    case Map.get(state, :marginal_state_belief) do
      list when is_list(list) and list != [] -> format_list(list, 5)
      _ -> "not recorded in the event log (only a live agent shows them)"
    end
  end

  # Studio S13 -- show the Studio banner when this agent is tracked in
  # `AgentPlane.Instances`.  Cheap lookup; safe to call on every render.
  defp tracked_in_studio?(agent_id) when is_binary(agent_id) do
    match?({:ok, _}, AgentPlane.Instances.get(agent_id))
  end

  defp tracked_in_studio?(_), do: false
end
