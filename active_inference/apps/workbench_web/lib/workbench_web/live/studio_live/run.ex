defmodule WorkbenchWeb.StudioLive.Run do
  @moduledoc """
  Studio S8 -- full-parity attached episode runner.

  Reproduces every user-visible element of `LabsLive.Run` (maze view,
  belief heatmap, policy-direction bar chart, predicted-trajectory
  overlay, full telemetry, Step / Run / Pause / Reset / Stop) and
  additionally exposes:

    * Detach (keeps agent `:live`, ends the episode only)
    * Archive / Trash shortcuts (ends episode + transitions agent)
    * Per-agent lifecycle panel link (`/studio/agents/:agent_id`)
    * Glass trace link
    * State badge + source + spec + recipe metadata

  The episode is already attached before the LV mounts -- callers
  reach this route via `StudioController.run_recipe/2` or
  `StudioLive.New`.  The session_id in the URL locates the
  `WorkbenchWeb.Episode` GenServer via `Registry`.
  """
  use WorkbenchWeb, :live_view

  alias AgentPlane.Instances
  alias WorkbenchWeb.Components.{MazeView, PolicyVisual}
  alias WorkbenchWeb.{Episode, RunControls}
  alias WorldModels.Bus

  @impl true
  def mount(%{"session_id" => session_id}, _session, socket) do
    # Issue #43: only the browser that started this run may see or drive it.
    authorized? = WorkbenchWeb.RunOwners.owner?(session_id, socket.assigns[:owner_id])

    {summary, episode_alive?} =
      if authorized? do
        case Episode.inspect_state(session_id) do
          {:error, _} -> {nil, false}
          summary -> {summary, true}
        end
      else
        {nil, false}
      end

    agent_id =
      case summary do
        %{agent: %{agent_id: aid}} when is_binary(aid) -> aid
        _ -> nil
      end

    instance =
      case agent_id && Instances.get(agent_id) do
        {:ok, inst} -> inst
        _ -> nil
      end

    if connected?(socket) and is_binary(agent_id) do
      Bus.subscribe_agent(agent_id)
    end

    {:ok,
     assign(socket,
       page_title: "Studio run",
       authorized?: authorized?,
       session_id: session_id,
       episode_alive?: episode_alive?,
       # A finished run can still be reset or stopped; it only has no next step.
       finished?: finished?(summary),
       stepping?: false,
       reset_pending?: false,
       summary: summary,
       history: [],
       recent_events: [],
       agent_id: agent_id,
       instance: instance,
       auto_running?: false,
       error: nil,
       qwen_page_type: :studio_run,
       qwen_page_key: session_id,
       qwen_page_title: "Studio run · " <> session_id
     )}
  end

  # -- Events ---------------------------------------------------------------

  @impl true
  # Unauthorised viewers can never trigger any lifecycle/step event.
  def handle_event(_event, _params, %{assigns: %{authorized?: false}} = socket),
    do: {:noreply, socket}

  # An "off" control can still be clicked (see RunControls): it does nothing.
  def handle_event(event, _params, %{assigns: %{episode_alive?: false}} = socket)
      when event in ["step", "run_all", "reset", "stop_episode"],
      do: {:noreply, socket}

  def handle_event(event, _params, %{assigns: %{stepping?: busy?, finished?: end?}} = socket)
      when event in ["step", "run_all"] and (busy? or end?),
      do: {:noreply, socket}

  def handle_event("run_all", _params, %{assigns: %{auto_running?: true}} = socket),
    do: {:noreply, socket}

  # The step runs in a task: the browser reloads the page when an answer takes 30 s,
  # which a deep plan in a large maze can, and Stop must work meanwhile.
  def handle_event("step", _params, socket) do
    {:noreply, RunControls.start_step(socket, socket.assigns.session_id)}
  end

  def handle_event("run_all", _params, socket) do
    send(self(), :tick)
    {:noreply, assign(socket, auto_running?: true)}
  end

  def handle_event("pause", _params, socket) do
    {:noreply, assign(socket, auto_running?: false)}
  end

  # The step in progress ends first; the page must not wait for it.
  def handle_event("reset", _params, %{assigns: %{stepping?: true}} = socket),
    do: {:noreply, assign(socket, reset_pending?: true, auto_running?: false)}

  def handle_event("reset", _params, %{assigns: %{session_id: sid}} = socket) do
    note =
      case Episode.reset(sid) do
        {:error, :already_attached} ->
          "This run has finished and its agent is now used by another run, so it cannot be reset."

        {:ok, :learning_kept} ->
          "World, step counter and the agent's belief about where it is are back at the start; the attached agent keeps what it has learned (Stop and start a new run for a fresh agent)."

        {:error, {why, _}} when why in [:agent_unavailable, :world_failed] ->
          "The reset did not complete, so this run is stopped. Try Reset again."

        _ ->
          nil
      end

    case Episode.inspect_state(sid) do
      {:error, reason} ->
        {:noreply, elem(step_failed(socket, reason), 0)}

      summary ->
        {:noreply,
         assign(socket,
           history: [],
           summary: summary,
           finished?: finished?(summary),
           auto_running?: false,
           recent_events: [],
           error: note
         )}
    end
  end

  def handle_event("stop_episode", _params, socket) do
    sid = socket.assigns.session_id
    aid = socket.assigns.agent_id
    socket = RunControls.stop(socket, sid)

    if agent_owner?(socket) do
      _ = AgentPlane.Runtime.stop_tracked(aid)
    end

    {:noreply, assign(socket, episode_alive?: false, auto_running?: false)}
  end

  def handle_event("detach", _params, socket) do
    :ok = Episode.stop_attached(socket.assigns.session_id)

    {:noreply, push_navigate(socket, to: ~p"/studio")}
  end

  def handle_event("archive", _, socket), do: lifecycle(socket, &AgentPlane.Runtime.archive/1)
  def handle_event("trash", _, socket), do: lifecycle(socket, &AgentPlane.Runtime.trash/1)

  def handle_event(_, _, socket), do: {:noreply, socket}

  # Issue #145: Stop/Archive/Trash act on the AGENT, so owning the session is
  # not enough -- the agent itself must belong to this browser.
  defp agent_owner?(socket) do
    is_binary(socket.assigns.agent_id) and
      WorkbenchWeb.RunOwners.agent_owner?(socket.assigns.agent_id, socket.assigns[:owner_id])
  end

  defp lifecycle(socket, fun) do
    aid = socket.assigns.agent_id

    if agent_owner?(socket) do
      :ok = Episode.stop_attached(socket.assigns.session_id)

      case fun.(aid) do
        {:ok, _} -> {:noreply, push_navigate(socket, to: ~p"/studio/agents/#{aid}")}
        {:error, reason} -> {:noreply, assign(socket, error: inspect(reason))}
      end
    else
      {:noreply, socket}
    end
  end

  # -- Tick + bus -----------------------------------------------------------

  @impl true
  def handle_info(:tick, %{assigns: %{auto_running?: false}} = socket), do: {:noreply, socket}
  def handle_info(:tick, %{assigns: %{episode_alive?: false}} = socket), do: {:noreply, socket}

  def handle_info(:tick, %{assigns: %{stepping?: true}} = socket), do: {:noreply, socket}

  def handle_info(:tick, socket),
    do: {:noreply, RunControls.start_step(socket, socket.assigns.session_id)}

  def handle_info({:world_event, event}, socket) do
    {:noreply,
     assign(socket, recent_events: [event | socket.assigns.recent_events] |> Enum.take(20))}
  end

  # -- Step result ----------------------------------------------------------

  @impl true
  def handle_async(:step, {:ok, result}, socket) do
    {socket, done?} = socket |> assign(stepping?: false) |> step_done(result)

    cond do
      # Reset was pressed while this step was being computed.
      socket.assigns.reset_pending? ->
        handle_event("reset", %{}, assign(socket, reset_pending?: false))

      not done? and socket.assigns.auto_running? ->
        Process.send_after(self(), :tick, 150)
        {:noreply, socket}

      true ->
        {:noreply, socket}
    end
  end

  def handle_async(:step, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, stepping?: false, auto_running?: false, reset_pending?: false)}

  # -- Helpers --------------------------------------------------------------

  defp step_done(socket, {result, summary}) do
    with {:ok, entry} <- result,
         %{steps: _} <- summary do
      {assign(socket,
         history: socket.assigns.history ++ [entry],
         summary: summary,
         episode_alive?: true
       ), false}
    else
      {:done, summary} ->
        {assign(socket, summary: summary, auto_running?: false, finished?: true), true}

      {:error, reason} ->
        step_failed(socket, reason)
    end
  end

  defp finished?(%{terminal?: terminal?, steps: steps, max_steps: max}),
    do: terminal? or steps >= max

  defp finished?(_), do: false

  defp step_failed(socket, {:action_failed, why}) do
    {assign(socket, auto_running?: false, error: "This step failed: " <> why), true}
  end

  # Only Reset and Stop make sense now, as after a finished run (issue #320).
  defp step_failed(socket, {:world_failed, reason}) do
    {assign(socket,
       auto_running?: false,
       finished?: true,
       error: "The world could not go on: #{inspect(reason, limit: 5)}. Reset to start again."
     ), true}
  end

  # A slow step is not a dead episode (issue #183): the controls stay usable.
  defp step_failed(socket, :timeout) do
    {assign(socket, auto_running?: false, error: "The step is taking longer than 30 s."), true}
  end

  defp step_failed(socket, {:agent_unavailable, {:exit, {:timeout, _}}}) do
    {assign(socket,
       auto_running?: false,
       error: "The agent did not finish this step in time. It may need a shorter horizon."
     ), true}
  end

  defp step_failed(socket, {:agent_unavailable, _}) do
    {assign(socket,
       auto_running?: false,
       episode_alive?: false,
       error: "The agent was stopped, so this run cannot continue."
     ), true}
  end

  defp step_failed(socket, _reason) do
    {assign(socket, auto_running?: false, episode_alive?: false, error: "Episode ended."), true}
  end

  # -- Render ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/studio"}>&larr; Studio</.link></p>
    <h1>Run <code class="inline"><%= @session_id %></code></h1>

    <%= if @instance do %>
      <p style="color:#9cb0d6;">
        <.state_badge state={@instance.state} />
        &middot; <code class="inline"><%= @instance.agent_id %></code>
        &middot; spec: <code class="inline"><%= @instance.spec_id %></code>
        <%= if @instance.recipe_slug do %>
          &middot; recipe:
          <.link navigate={~p"/cookbook/#{@instance.recipe_slug}"}><%= @instance.recipe_slug %></.link>
        <% end %>
        &middot; source: <%= @instance.source %>
      </p>
    <% end %>

    <%!-- Always there: a card that appears above the controls would make the browser
         rebuild them, and the pressed one lose the focus (issue #334). --%>
    <div id="studio-run-error" role="alert">
      <div :if={@error} class="card" style="border-color:#fb7185;background:#2a1619;">
        <p style="color:#fb7185;margin:0;"><%= @error %></p>
      </div>
    </div>

    <div class="grid-2">
      <div>
        <div class="card">
          <h2>Control</h2>
          <RunControls.control event="step" off={not @episode_alive? or @finished? or @stepping? or @auto_running?}>Step</RunControls.control>
          <RunControls.control event="run_all" off={not @episode_alive? or @finished? or @auto_running? or @stepping?}>Run</RunControls.control>
          <RunControls.control event="pause" off={not @auto_running?}>Pause</RunControls.control>
          <RunControls.control event="reset" off={not @episode_alive?}>Reset</RunControls.control>
          <RunControls.control event="stop_episode" off={not @episode_alive?}>Stop</RunControls.control>
          <RunControls.step_status stepping?={@stepping?} auto_running?={@auto_running?} />
        </div>

        <div class="card">
          <h2>Session</h2>
          <%= if @agent_id do %>
            <p>Agent: <code class="inline"><%= @agent_id %></code></p>
          <% end %>
          <%= if @instance do %>
            <p>
              <.link navigate={~p"/studio/agents/#{@agent_id}"} class="btn">
                Lifecycle panel &rarr;
              </.link>
              <a class="btn" href={"/glass/agent/#{@agent_id}"} target="_blank" rel="noopener noreferrer">
                Open in Glass
              </a>
            </p>
          <% end %>
        </div>

        <div class="card">
          <h2>Attach lifecycle</h2>
          <button class="btn" phx-click="detach" disabled={is_nil(@agent_id)}>
            Detach (keep agent live)
          </button>
          <button class="btn" phx-click="archive" disabled={is_nil(@agent_id)}>Archive</button>
          <button class="btn" phx-click="trash" disabled={is_nil(@agent_id)}>Trash</button>
          <p style="font-size:12px;color:#9cb0d6;margin-top:8px;">
            <strong>Detach</strong> leaves the agent <code class="inline">:live</code>.
            <strong>Stop</strong> (above) terminates the agent.
            <strong>Archive / Trash</strong> also end the episode.
          </p>
        </div>

        <%= if @summary do %>
          <div class="card">
            <h2>Telemetry</h2>
            <p>Last action: <code class="inline"><%= inspect(@summary.agent.last_action) %></code></p>
            <p>
              Min F = <%= min_fmt(@summary.agent.last_f) %>
              &nbsp; Min G = <%= min_fmt(@summary.agent.last_g) %>
            </p>
          </div>
        <% end %>
      </div>

      <div>
        <%= if @summary do %>
          <div class="card">
            <h2>World state</h2>
            <MazeView.maze_view maze={@summary.world.maze} pos={@summary.world.pos} />
            <p>
              Position: <code class="inline"><%= inspect(@summary.world.pos) %></code>
              <%= if @summary.terminal? do %>
                &nbsp; <span class="tag verified">goal reached</span>
              <% end %>
            </p>
            <p>Steps: <%= @summary.steps %> / <%= @summary.max_steps %></p>
          </div>

          <div class="card">
            <h2>Agent beliefs (marginal over policies)</h2>
            <MazeView.belief_heatmap maze={@summary.world.maze}
                              beliefs={@summary.agent.marginal_state_belief} />
          </div>

          <div class="card">
            <h2>Policy posterior &mdash; by direction</h2>
            <PolicyVisual.policy_bars summary={@summary} />
          </div>

          <div class="card">
            <h2>Predicted trajectory</h2>
            <PolicyVisual.trajectory_overlay maze={@summary.world.maze} summary={@summary} />
          </div>
        <% else %>
          <div class="card">
            <p style="color:#9cb0d6;">
              Session not found.  It may have been detached or the episode terminated.
              <.link navigate={~p"/studio"}>Back to Studio.</.link>
            </p>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # -- View helpers (copied from LabsLive.Run for parity) -------------------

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

  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 3)
  defp fmt(x), do: to_string(x)
  defp min_fmt([]), do: "—"
  defp min_fmt(l), do: l |> Enum.min() |> fmt()
end
