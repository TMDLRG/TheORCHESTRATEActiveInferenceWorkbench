defmodule WorkbenchWeb.LabsLive.Run do
  @moduledoc """
  Expansion Phase K — run ANY saved spec against ANY registered maze.

  Orthogonal to `/world`:

  - `/world` is the *express novice* flow: pick a maze; the page auto-
    builds a bundle tailored to that maze and boots a supervised agent.
  - `/labs/run` is the *workbench matrix*: pick a spec (one of the five
    seeded examples or any user-saved composition) and a maze, compile
    via `WorkbenchWeb.SpecCompiler.compile/3`, and run the resulting
    agent inside the existing `WorkbenchWeb.Episode` machinery.

  The LV owns the episode lifecycle (Run/Pause/Reset/Stop) and renders
  the same live visuals as `/world`, plus the policy-direction bar chart
  and the planned-trajectory overlay introduced in Phase L.
  """
  use WorkbenchWeb, :live_view

  alias SharedContracts.Blanket
  alias WorkbenchWeb.Components.{FreeEnergy, MazeView, PolicyVisual}
  alias WorkbenchWeb.Cookbook.RecipeSpec
  alias WorkbenchWeb.{Episode, RunControls, SpecCompiler}
  alias WorldModels.{AgentRegistry, Bus}
  alias WorldPlane.Worlds

  @impl true
  def mount(params, _session, socket) do
    mazes = Worlds.all()
    recipe = params["recipe"] && RecipeSpec.register(params["recipe"])
    specs = AgentRegistry.list_specs()

    # D6 / G8 -- accept `?recipe=<slug>` and `?world=<id>` so the cookbook
    # "Run in Labs" button boots a recipe directly.  Also show a banner so
    # the user sees which recipe they are running.
    recipe_banner = recipe_hint(params)

    selected_spec_id =
      cond do
        is_binary(params["spec_id"]) ->
          params["spec_id"]

        # D6 -- `?recipe=` selects the recipe's own spec (issue #37), so the
        # learner can immediately hit "Create agent + world". A recipe that
        # cannot run selects nothing and says why.
        match?({:ok, _}, recipe) ->
          elem(recipe, 1).spec.id

        recipe != nil ->
          nil

        true ->
          (List.first(specs) || %{id: nil}).id
      end

    selected_world_id =
      cond do
        # `?world=<id>` is the cookbook-friendly form.
        wanted = params["world"] || params["world_id"] ->
          case Enum.find(mazes, &(Atom.to_string(&1.id) == wanted)) do
            nil -> (List.first(mazes) || %{id: nil}).id
            world -> world.id
          end

        match?({:ok, _}, recipe) ->
          elem(recipe, 1).world

        true ->
          (List.first(mazes) || %{id: nil}).id
      end

    {:ok,
     socket
     |> assign(
       page_title: "Labs",
       specs: specs,
       mazes: mazes,
       selected_spec_id: selected_spec_id,
       selected_world_id: selected_world_id,
       compile_preview: nil,
       episode_pid: nil,
       session_id: nil,
       stepping?: false,
       reset_pending?: false,
       agent_id: nil,
       spec_id: nil,
       running?: false,
       auto_running?: false,
       summary: nil,
       history: [],
       recent_events: [],
       recipe_banner: recipe_banner,
       error: recipe_error(recipe),
       qwen_page_type: :labs_run,
       qwen_page_key: (recipe_banner && recipe_banner["slug"]) || selected_spec_id,
       qwen_page_title:
         "Labs" <> if(recipe_banner, do: " · " <> (recipe_banner["title"] || ""), else: "")
     )
     |> refresh_preview()}
  end

  defp recipe_hint(%{"recipe" => slug}) when is_binary(slug) do
    case WorkbenchWeb.Cookbook.Loader.get(slug) do
      nil -> nil
      recipe -> recipe
    end
  end

  defp recipe_hint(_), do: nil

  defp milestone(%{goal_reached?: true, steps: n}), do: "Goal reached after #{n} steps."

  defp milestone(%{terminal?: true, steps: n}),
    do: "The run ended without the goal after #{n} steps."

  defp milestone(%{steps: n, max_steps: max}) when n >= max,
    do: "Stopped after #{n} steps without reaching the goal."

  defp milestone(_), do: ""

  defp recipe_error({:error, why}), do: "This recipe cannot run in Labs: " <> why
  defp recipe_error(_), do: nil

  # -- Events ----------------------------------------------------------------

  @impl true
  def handle_event("select_spec", %{"spec_id" => id}, socket) do
    {:noreply, socket |> assign(selected_spec_id: id, error: nil) |> refresh_preview()}
  end

  def handle_event("select_world", %{"world_id" => id}, socket) when is_binary(id) do
    # Issue #97: resolve against the catalogue by string, never by atom.
    case Enum.find(Worlds.all(), &(Atom.to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      world ->
        {:noreply, socket |> assign(selected_world_id: world.id, error: nil) |> refresh_preview()}
    end
  end

  def handle_event("create_episode", _params, socket) do
    case socket.assigns.compile_preview do
      %{status: :ok, bundle: bundle, maze: maze, spec: spec} ->
        do_create_episode(socket, spec, maze, bundle)

      %{status: :error, reason: reason} ->
        {:noreply,
         assign(socket, error: "Compile failed: #{WorkbenchWeb.SpecErrors.describe(reason)}")}

      nil ->
        {:noreply, socket}
    end
  end

  # The step runs in a task: the browser reloads the page when an answer takes 30 s,
  # which a deep plan in a large maze can, and Stop must work meanwhile.
  def handle_event("step", _params, %{assigns: %{episode_pid: pid, stepping?: false}} = socket)
      when not is_nil(pid) do
    {:noreply, RunControls.start_step(socket, pid)}
  end

  # An "off" control can still be clicked (see RunControls): it does nothing.
  def handle_event(
        "run_all",
        _params,
        %{assigns: %{auto_running?: on?, stepping?: busy?}} = socket
      )
      when on? or busy?,
      do: {:noreply, socket}

  def handle_event("run_all", _params, %{assigns: %{episode_pid: pid}} = socket)
      when not is_nil(pid) do
    send(self(), :tick)
    {:noreply, assign(socket, auto_running?: true)}
  end

  def handle_event("pause", _params, socket), do: {:noreply, assign(socket, auto_running?: false)}

  # The step in progress ends first; the page must not wait for it.
  def handle_event("reset", _params, %{assigns: %{stepping?: true}} = socket),
    do: {:noreply, assign(socket, reset_pending?: true, auto_running?: false)}

  def handle_event("reset", _params, %{assigns: %{episode_pid: pid}} = socket)
      when not is_nil(pid) do
    with :ok <- Episode.reset(pid),
         %{} = summary <- fresh_summary(pid) do
      {:noreply,
       assign(socket,
         history: [],
         summary: summary,
         running?: true,
         auto_running?: false,
         recent_events: []
       )}
    else
      {:error, reason} -> {:noreply, episode_lost(socket, reason)}
    end
  end

  def handle_event("stop", _params, %{assigns: %{episode_pid: pid}} = socket)
      when not is_nil(pid) do
    socket = RunControls.stop(socket, pid)

    if is_binary(socket.assigns[:session_id]),
      do: WorkbenchWeb.RunOwners.release(socket.assigns.session_id)

    {:noreply,
     socket
     |> assign(episode_pid: nil, session_id: nil, running?: false, auto_running?: false)
     |> WorkbenchWeb.Qwen.Hook.refresh()}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  # -- Tick + bus -----------------------------------------------------------

  @impl true
  def handle_info(:tick, %{assigns: %{auto_running?: false}} = socket), do: {:noreply, socket}
  def handle_info(:tick, %{assigns: %{episode_pid: nil}} = socket), do: {:noreply, socket}

  def handle_info(:tick, %{assigns: %{stepping?: true}} = socket), do: {:noreply, socket}

  def handle_info(:tick, socket),
    do: {:noreply, RunControls.start_step(socket, socket.assigns.episode_pid)}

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

  # -- Helpers ---------------------------------------------------------------

  defp refresh_preview(%{assigns: %{selected_spec_id: nil}} = socket), do: socket

  defp refresh_preview(
         %{assigns: %{selected_spec_id: spec_id, selected_world_id: world_id}} = socket
       ) do
    with {:ok, spec} <- AgentRegistry.fetch_spec(spec_id),
         :ok <- SpecCompiler.validate(spec),
         maze when not is_nil(maze) <- Worlds.fetch(world_id),
         {:ok, bundle, agent_opts} <-
           SpecCompiler.compile(spec, maze, blanket: Blanket.maze_default()) do
      preview = %{
        status: :ok,
        spec: spec,
        maze: maze,
        bundle: bundle,
        dims: bundle.dims,
        planner: Keyword.get(agent_opts, :planner, :naive),
        extra_actions: Keyword.get(agent_opts, :extra_actions, []),
        episode_opts: SpecCompiler.episode_opts(agent_opts)
      }

      assign(socket, compile_preview: preview)
    else
      {:error, reason} ->
        assign(socket, compile_preview: %{status: :error, reason: reason})

      :error ->
        assign(socket, compile_preview: %{status: :error, reason: :unknown_spec})

      nil ->
        assign(socket, compile_preview: %{status: :error, reason: :unknown_world})
    end
  end

  defp do_create_episode(socket, spec, maze, bundle) do
    # The spec's own blanket (its channels / action vocabulary), and the
    # planner, perception and learner settings the compiler read off the canvas.
    {:ok, blanket} = SpecCompiler.agent_blanket(spec, maze)
    goal_idx = SpecCompiler.goal_idx(maze)
    episode_opts = socket.assigns.compile_preview.episode_opts

    session_id = "labs-session-" <> short_id()
    agent_id = "agent-labs-" <> short_id()
    mode = Application.get_env(:workbench_web, :labs_mode, :pure)

    # Unlinked start so the running episode survives when the user
    # clicks Guide / Credits / any global nav link.  Return via the
    # "Running sessions" chip in the global nav or by URL.
    {:ok, pid} =
      Episode.start_detached(
        [
          session_id: session_id,
          maze: maze,
          blanket: blanket,
          bundle: bundle,
          agent_id: agent_id,
          max_steps: max_steps(maze),
          goal_idx: goal_idx,
          mode: mode
        ] ++ episode_opts
      )

    # Issue #87: the creator owns the run (chip + /studio/run/:id); released on stop.
    :ok = WorkbenchWeb.RunOwners.claim(session_id, socket.assigns[:owner_id])
    # ... and its agent, whose trace Glass shows only to this browser.
    :ok = WorkbenchWeb.RunOwners.claim_agent(agent_id, socket.assigns[:owner_id])

    if connected?(socket), do: Bus.subscribe_agent(agent_id)

    if mode == :pure, do: _ = AgentRegistry.attach_live(agent_id, spec.id)

    {:noreply,
     socket
     |> RunControls.cancel_step()
     |> assign(
       qwen_page_key: RecipeSpec.slug(spec.id) || spec.id,
       episode_pid: pid,
       session_id: session_id,
       agent_id: agent_id,
       spec_id: spec.id,
       error: nil,
       running?: true,
       auto_running?: false,
       history: [],
       recent_events: [],
       summary: Episode.inspect_state(pid)
     )
     |> WorkbenchWeb.Qwen.Hook.refresh()}
  end

  defp step_done(socket, {result, summary}) do
    case result do
      {:ok, entry} ->
        case summary do
          %{} = summary ->
            {assign(socket, history: socket.assigns.history ++ [entry], summary: summary), false}

          {:error, reason} ->
            {episode_lost(socket, reason), true}
        end

      {:done, summary} ->
        {assign(socket, summary: summary, auto_running?: false, running?: false), true}

      {:error, reason} ->
        {episode_lost(socket, reason), true}
    end
  end

  # A summary map carries `:steps`; everything else is `{:error, reason}`.
  defp fresh_summary(pid), do: Episode.inspect_state(pid)

  # Issue #184: a crashed or stuck Episode used to take the page down with it.
  # The last state stays on screen; a dead Episode is let go of.
  defp episode_lost(socket, :timeout) do
    assign(socket, auto_running?: false, error: "The episode is still busy with a long step.")
  end

  # The episode is fine and still at its last step.
  defp episode_lost(socket, {:action_failed, why}),
    do: assign(socket, auto_running?: false, error: "This step failed: " <> why)

  defp episode_lost(socket, {:world_failed, reason}) do
    assign(socket,
      auto_running?: false,
      error: "The world could not go on: #{inspect(reason, limit: 5)}. Reset to start again."
    )
  end

  defp episode_lost(socket, _reason) do
    if is_binary(socket.assigns[:session_id]),
      do: WorkbenchWeb.RunOwners.release(socket.assigns.session_id)

    assign(socket,
      auto_running?: false,
      running?: false,
      episode_pid: nil,
      session_id: nil,
      error: "The episode ended unexpectedly. Create a new one to continue."
    )
  end

  defp max_steps(maze), do: maze.width * maze.height * 4
  defp short_id, do: :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)

  # -- Render ----------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Labs — run any agent in any world</h1>

    <%= if @recipe_banner do %>
      <div class="card" style="border-color:#b3863a;background:#1a1612;">
        <h3 style="margin-top:0;color:#d8b56c;">
          Running recipe: <%= @recipe_banner["title"] %>
        </h3>
        <p style="color:#9cb0d6;font-size:13px;margin:0 0 6px;">
          Expected: <%= get_in(@recipe_banner, ["runtime", "expected_outcome"]) %>
        </p>
        <p style="font-size:12px;margin:0;">
          Recipe page: <a href={"/cookbook/" <> (@recipe_banner["slug"] || "")}>
            /cookbook/<%= @recipe_banner["slug"] %> &rarr;
          </a>
        </p>
      </div>
    <% end %>

    <%!-- Always there: a card that appears above the controls would make the browser
         rebuild them, and the pressed one lose the focus (issue #334). --%>
    <div id="labs-error" role="alert">
      <div :if={@error} class="card" style="border-color:#fb7185;background:#2a1619;">
        <p style="color:#fb7185;margin:0;"><%= @error %></p>
      </div>
    </div>

    <p style="color:#9cb0d6; max-width:780px;">
      Open a dedicated Workbench lab, or use the matrix runner below to pick a
      saved spec and a maze. The matrix path uses <code class="inline">SpecCompiler</code>
      to derive a bundle, boot a supervised episode, and wire it through Glass.
    </p>

    <div class="card" style="border-color:#0f766e;background:#0f1f2a;">
      <h2 style="margin-top:0;">Bird Labs</h2>
      <p style="color:#9cb0d6;max-width:900px;">
        These are dedicated LiveView labs, separate from the spec x maze matrix.
        They run native Jido Active Inference agents and expose the relevant
        beliefs, policies, and world state.
      </p>
      <div class="grid-2">
        <div class="card" style="margin-bottom:0;">
          <h3>Birdsong Call-Response</h3>
          <p>
            Teach a motif songbook, run Jido Perceive -> Plan -> Act, inspect
            F, G, q(pi), and play the generated response WAV.
          </p>
          <.link navigate={~p"/labs/birdsong-call-response"} class="btn primary">
            Open Birdsong lab ->
          </.link>
        </div>
        <div class="card" style="margin-bottom:0;">
          <h3>Bird Meadow</h3>
          <p>
            Run the existing multi-agent meadow with token hearing, singing,
            per-bird beliefs, and meadow-world telemetry.
          </p>
          <.link navigate={~p"/labs/meadow"} class="btn">
            Open Meadow lab ->
          </.link>
        </div>
      </div>
    </div>

    <div class="grid-2">
      <div>
        <div class="card">
          <h2>1. Pick agent spec</h2>
          <form id="labs-run-select-spec" phx-change="select_spec">
            <label for="labs-spec">Agent spec</label>
            <select id="labs-spec" name="spec_id">
              <option :if={is_nil(@selected_spec_id)} value="" selected>(select)</option>
              <%= for s <- @specs do %>
                <option value={s.id} selected={@selected_spec_id == s.id}>
                  <%= spec_label(s) %>
                </option>
              <% end %>
            </select>
          </form>
        </div>

        <div class="card">
          <h2>2. Pick world</h2>
          <form id="labs-run-select-world" phx-change="select_world">
            <label for="labs-world">World</label>
            <select id="labs-world" name="world_id">
              <%= for m <- @mazes do %>
                <option value={m.id} selected={@selected_world_id == m.id}>
                  <%= m.name %>
                </option>
              <% end %>
            </select>
          </form>
        </div>

        <div class="card">
          <h2>3. Compilation preview</h2>
          <%= case @compile_preview do %>
            <% %{status: :ok} = p -> %>
              <p>
                <strong>Spec:</strong> <code class="inline"><%= p.spec.id %></code>
                &middot; archetype <code class="inline"><%= p.spec.archetype_id %></code>
              </p>
              <p>
                <strong>World:</strong> <%= p.maze.name %>
                &middot; <%= p.maze.width %>×<%= p.maze.height %> tiles
              </p>
              <p>
                <strong>Bundle dims:</strong>
                n_states=<%= p.dims.n_states %>, n_obs=<%= p.dims.n_obs %>
              </p>
              <p>
                <strong>Planner:</strong> <span class={"tag " <> planner_tag(p.planner)}><%= p.planner %></span>
                <%= if p.extra_actions != [] do %>
                  &middot; <strong>learners:</strong>
                  <%= for m <- p.extra_actions do %>
                    <span class="tag verified"><%= inspect(m) |> String.replace("Elixir.", "") %></span>
                  <% end %>
                <% end %>
              </p>

            <% %{status: :error, reason: reason} -> %>
              <p style="color:#fca5a5;">Compile failed: <%= WorkbenchWeb.SpecErrors.describe(reason) %></p>

            <% _ -> %>
              <p style="color:#9cb0d6;">Pick a spec and a world.</p>
          <% end %>
        </div>

        <div class="card">
          <h2>4. Control</h2>
          <button class="btn primary" phx-click="create_episode"
                  disabled={not match?(%{status: :ok}, @compile_preview)}>
            Create agent + world
          </button>
          <RunControls.control event="step" off={is_nil(@episode_pid) or @stepping? or @auto_running?}>Step</RunControls.control>
          <RunControls.control event="run_all" off={is_nil(@episode_pid) or @auto_running? or @stepping?}>Run</RunControls.control>
          <RunControls.control event="pause" off={not @auto_running?}>Pause</RunControls.control>
          <RunControls.control event="reset" off={is_nil(@episode_pid)}>Reset</RunControls.control>
          <RunControls.control event="stop" off={is_nil(@episode_pid)}>Stop</RunControls.control>
          <RunControls.step_status stepping?={@stepping?} auto_running?={@auto_running?} />
        </div>

        <%= if @agent_id do %>
          <div class="card">
            <h2>Live agent</h2>
            <p>Agent: <code class="inline"><%= @agent_id %></code></p>
            <p>Spec: <code class="inline"><%= @spec_id %></code></p>
            <a class="btn" href={"/glass/agent/#{@agent_id}"}>Open in Glass Engine</a>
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
              <WorkbenchWeb.Components.MazeView.end_tag summary={@summary} />
            </p>
            <p>Steps: <%= @summary.steps %> / <%= @summary.max_steps %></p>
            <%!-- Only what matters is announced; the counter changes every 150 ms (#269). --%>
            <p id="labs-milestone" role="status"><%= milestone(@summary) %></p>
          </div>

          <div class="card">
            <h2>Agent beliefs (marginal over policies)</h2>
            <MazeView.belief_heatmap maze={@summary.world.maze}
                              beliefs={@summary.agent.marginal_state_belief} />
          </div>

          <div class="card">
            <h2>Policy posterior — by direction</h2>
            <PolicyVisual.policy_bars summary={@summary} />
          </div>

          <div class="card">
            <h2>Predicted trajectory</h2>
            <PolicyVisual.trajectory_overlay maze={@summary.world.maze} summary={@summary} />
          </div>

          <div class="card">
            <h2>Telemetry</h2>
            <p>Last action: <code class="inline"><%= inspect(@summary.agent.last_action) %></code></p>
            <p>
              <FreeEnergy.min_f f={@summary.agent.last_f} f_exact={@summary.agent[:last_f_exact]} />
              &nbsp; Min G = <%= min_fmt(@summary.agent.last_g) %>
            </p>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  # -- View helpers ---------------------------------------------------------

  # What the L5 example is called depends on whether the two-level agent has shipped
  # (`WorldModels.Spec.TwoLevelRelease`): "one agent, two levels", or, as since #65,
  # "design; runs one level".
  defp l5_label, do: WorldModels.Spec.TwoLevelRelease.text(:run_label)

  defp spec_label(%{id: id, archetype_id: arch}) do
    friendly =
      cond do
        String.starts_with?(id, "example-l1") -> "Example — L1 Hello POMDP"
        String.starts_with?(id, "example-l2") -> "Example — L2 Epistemic explorer"
        String.starts_with?(id, "example-l3") -> "Example — L3 Sophisticated planner"
        String.starts_with?(id, "example-l4") -> "Example — L4 Dirichlet learner"
        String.starts_with?(id, "example-l5") -> l5_label()
        slug = RecipeSpec.slug(id) -> "Recipe — " <> slug
        true -> id
      end

    "#{friendly}  ·  #{arch}"
  end

  defp planner_tag(:sophisticated), do: "verified"
  defp planner_tag(:hierarchical), do: "discrete"
  defp planner_tag(:naive), do: "discrete"
  defp planner_tag(_), do: "uncertain"

  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 3)
  defp fmt(x), do: to_string(x)
  defp min_fmt([]), do: "—"
  defp min_fmt(l), do: l |> Enum.min() |> fmt()
end
