defmodule WorkbenchWeb.StudioLive.New do
  @moduledoc """
  Studio S7 -- new-run picker with full Labs-parity spec+world picker +
  compilation preview.  Three flows on top:

    1. **Attach existing agent** -- pick an `:live` or `:stopped` tracked
        agent + a world; preflight compatibility check; attach via
        `Episode.attach/1`.
    2. **Instantiate from spec** -- pick a seeded spec + world; compile
        via `SpecCompiler.compile/3` with a live preview; then spawn a
        tracked agent via `Runtime.start_tracked_agent/2` and attach.
    3. **Build from recipe** -- pick a cookbook slug; the recipe-to-spec
        mapping resolves to a seeded spec and the flow above runs.

  All three land on `/studio/run/:session_id` after booting a
  `WorkbenchWeb.Episode` via `attach/1`.
  """
  use WorkbenchWeb, :live_view

  require Logger

  alias AgentPlane.{Instance, Instances, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Cookbook.RecipeSpec
  alias WorkbenchWeb.{Cookbook.Loader, Episode, SpecCompiler}
  alias WorldModels.AgentRegistry
  alias WorldPlane.{Worlds, WorldRegistry}

  @impl true
  def mount(params, _session, socket) do
    default_recipe = params["recipe"]
    owner_id = socket.assigns[:owner_id]

    # Issue #145: a client-chosen ?agent= is honoured only for agents this
    # browser owns; the picker lists only owned agents too.
    default_agent =
      if WorkbenchWeb.RunOwners.agent_owner?(params["agent"], owner_id),
        do: params["agent"]

    recipe_world =
      case default_recipe && RecipeSpec.build(default_recipe) do
        {:ok, %{world: world}} -> world
        _ -> nil
      end

    specs = AgentRegistry.list_specs()
    mazes = Worlds.all()
    mine = MapSet.new(WorkbenchWeb.RunOwners.agent_ids_for(owner_id))

    agents =
      Enum.filter(Instances.list(states: [:live, :stopped]), &MapSet.member?(mine, &1.agent_id))

    # Issue #222: a stopped agent has no process to drive, so it is not offered.
    {attachable, stopped} =
      Enum.split_with(agents, &(&1.state == :live and is_pid(Runtime.whereis(&1.agent_id))))

    recipes = Loader.list()

    # If the URL names an agent, switch to the :attach flow and preselect.
    # The common origin is Builder -> post-Instantiate flash link, but any
    # /studio/agents/:id "New run with this agent" link lands here too.
    flow = initial_flow(default_recipe, default_agent)
    attachable? = Enum.any?(attachable, &(&1.agent_id == default_agent))

    default_world =
      world_id(params["world"]) || recipe_world ||
        (attachable? && agent_world(default_agent)) || nil

    {:ok,
     socket
     |> assign(
       page_title: "New Studio run",
       flow: flow,
       worlds: WorldRegistry.all(),
       mazes: mazes,
       specs: specs,
       agents: attachable,
       stopped_agents: stopped,
       recipes: recipes,
       selected_agent_id: if(attachable?, do: default_agent),
       selected_spec_id: (List.first(specs) || %{id: nil}).id,
       selected_recipe: default_recipe,
       selected_world_id: default_world || (List.first(mazes) || %{id: nil}).id,
       compile_preview: nil,
       preflight: nil,
       error:
         if(default_agent && !attachable?,
           do: "Agent #{default_agent} is not running, so it cannot be attached."
         ),
       qwen_page_type: :studio_new,
       qwen_page_key: default_recipe || default_agent,
       qwen_page_title: "Studio · New run"
     )
     |> refresh_preview()
     |> maybe_run_preflight()}
  end

  # Issue #332: the maze the agent was built for, or else the first one that fits it.
  # The old default, always the smallest maze, was a dead end for any other agent.
  defp agent_world(agent_id) do
    built_for =
      case Instances.get(agent_id) do
        {:ok, %Instance{world_id: id}} when not is_nil(id) -> Worlds.fetch(id) && id
        _ -> nil
      end

    built_for ||
      Enum.find_value(Worlds.all(), fn maze ->
        if Episode.check_compatibility(agent_id, maze.id) == :ok, do: maze.id
      end)
  end

  # World ids are resolved against the catalogue by name, never by atom.
  defp world_id(name) do
    case Enum.find(Worlds.all(), &(Atom.to_string(&1.id) == name)) do
      nil -> nil
      world -> world.id
    end
  end

  defp initial_flow(_recipe, agent) when is_binary(agent), do: :attach
  defp initial_flow(nil, _), do: :attach
  defp initial_flow(_recipe, _), do: :recipe

  # -- Events ---------------------------------------------------------------

  @impl true
  def handle_event("set_flow", %{"flow" => f}, socket) do
    # Issue #97: only the three offered flows; anything else is ignored.
    case WorkbenchWeb.SafeAtom.pick(f, [:attach, :spec, :recipe]) do
      nil ->
        {:noreply, socket}

      flow ->
        {:noreply,
         assign(socket, flow: flow, preflight: nil, error: nil)
         |> maybe_run_preflight()
         |> refresh_preview()}
    end
  end

  def handle_event("select_agent", %{"agent_id" => id}, socket) do
    # Issue #222: only agents the picker offers as attachable.
    id = if Enum.any?(socket.assigns.agents, &(&1.agent_id == id)), do: id
    world = (id && agent_world(id)) || socket.assigns.selected_world_id

    {:noreply,
     socket
     |> assign(selected_agent_id: id, selected_world_id: world, error: nil)
     |> maybe_run_preflight()}
  end

  def handle_event("select_spec", %{"spec_id" => id}, socket) do
    id = if id == "", do: nil, else: id
    {:noreply, socket |> assign(selected_spec_id: id, error: nil) |> refresh_preview()}
  end

  def handle_event("select_recipe", %{"recipe" => slug}, socket) do
    slug = if slug == "", do: nil, else: slug

    # The recipe's own world, unless it has none to run in.
    world =
      case RecipeSpec.build(slug) do
        {:ok, %{world: world}} -> world
        _ -> socket.assigns.selected_world_id
      end

    {:noreply,
     socket
     |> assign(selected_recipe: slug, selected_world_id: world, error: nil)
     |> refresh_preview()}
  end

  def handle_event("select_world", %{"world_id" => w}, socket) do
    {:noreply,
     socket
     |> assign(selected_world_id: world_id(w), error: nil)
     |> maybe_run_preflight()
     |> refresh_preview()}
  end

  def handle_event("start_attach", _, socket) do
    aid = socket.assigns.selected_agent_id
    wid = socket.assigns.selected_world_id

    cond do
      not is_binary(aid) ->
        {:noreply, assign(socket, error: "Pick an agent.")}

      is_nil(wid) ->
        {:noreply, assign(socket, error: "Pick a world.")}

      # Issue #145: attaching drives (and Stop/Archive/Trash then act on) the
      # agent, so it must belong to this browser.
      not WorkbenchWeb.RunOwners.agent_owner?(aid, socket.assigns[:owner_id]) ->
        {:noreply, assign(socket, error: "Selected agent is not registered.")}

      true ->
        try do
          planner_opts =
            with {:ok, %Instance{spec_id: sid}} <- Instances.get(aid) do
              Episode.planner_opts(sid, Worlds.fetch(wid))
            else
              _ -> []
            end

          opts = [agent_id: aid, world_id: wid, max_steps: Episode.max_steps(Worlds.fetch(wid))]

          case Episode.attach(opts ++ planner_opts) do
            {:ok, _pid, session_id} ->
              :ok = WorkbenchWeb.RunOwners.claim(session_id, socket.assigns[:owner_id])
              {:noreply, push_navigate(socket, to: ~p"/studio/run/#{session_id}")}

            {:error, reason} ->
              {:noreply, assign(socket, error: humanise(reason))}
          end
        rescue
          e -> {:noreply, assign(socket, error: "Crash: #{Exception.message(e)}")}
        catch
          k, r -> {:noreply, assign(socket, error: "#{k}: #{inspect(r)}")}
        end
    end
  end

  def handle_event("start_from_spec", _, socket) do
    Logger.info(
      "[studio.new] start_from_spec spec=#{inspect(socket.assigns.selected_spec_id)} world=#{inspect(socket.assigns.selected_world_id)}"
    )

    do_start_from_spec(socket, socket.assigns.flow)
  end

  def handle_event("start_from_recipe", _, socket) do
    Logger.info("[studio.new] start_from_recipe slug=#{inspect(socket.assigns.selected_recipe)}")

    if is_binary(socket.assigns.selected_recipe),
      do: socket |> assign(flow: :recipe) |> refresh_preview() |> do_start_from_spec(:recipe),
      else: {:noreply, assign(socket, error: "Pick a recipe.")}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp do_start_from_spec(socket, flow) do
    try do
      wid = socket.assigns.selected_world_id
      preview = socket.assigns.compile_preview

      cond do
        is_nil(wid) ->
          {:noreply, assign(socket, error: "Pick a world.")}

        not match?(%{status: :ok}, preview) ->
          {:noreply,
           assign(socket,
             error: "Compile preview is not ready.  Pick a spec + world first."
           )}

        true ->
          %{spec: spec, bundle: bundle, maze: maze} = preview
          goal_idx = SpecCompiler.goal_idx(maze)

          source = if flow == :recipe, do: :cookbook, else: :studio

          agent_id =
            "agent-" <>
              Atom.to_string(source) <>
              "-" <>
              (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))

          lifecycle_opts =
            [source: source, name: "#{flow}: #{spec.id}", world_id: maze.id]
            |> then(fn opts ->
              if flow == :recipe,
                do: Keyword.put(opts, :recipe_slug, socket.assigns.selected_recipe),
                else: opts
            end)

          with {:ok, blanket} <- SpecCompiler.agent_blanket(spec, maze),
               {:ok, %Instance{}, _pid} <-
                 Runtime.start_tracked_agent(
                   %{
                     agent_id: agent_id,
                     spec_id: spec.id,
                     bundle: bundle,
                     blanket: blanket,
                     goal_idx: goal_idx
                   },
                   lifecycle_opts
                 ),
               :ok <- WorkbenchWeb.RunOwners.claim_agent(agent_id, socket.assigns[:owner_id]),
               {:ok, _ep_pid, session_id} <-
                 Episode.attach(
                   [
                     agent_id: agent_id,
                     world_id: maze.id,
                     max_steps: Episode.max_steps(maze)
                   ] ++ Episode.planner_opts(spec.id, maze)
                 ) do
            :ok = WorkbenchWeb.RunOwners.claim(session_id, socket.assigns[:owner_id])
            {:noreply, push_navigate(socket, to: ~p"/studio/run/#{session_id}")}
          else
            {:error, reason} ->
              Logger.warning("[studio.new] start error: #{inspect(reason)}")
              {:noreply, assign(socket, error: humanise(reason))}

            other ->
              Logger.warning("[studio.new] start fallthrough: #{inspect(other)}")
              {:noreply, assign(socket, error: "Unexpected: #{inspect(other)}")}
          end
      end
    rescue
      e ->
        Logger.error("[studio.new] crash: #{Exception.format(:error, e, __STACKTRACE__)}")
        {:noreply, assign(socket, error: "Crash: #{Exception.message(e)}")}
    catch
      k, r ->
        Logger.error("[studio.new] catch #{k}: #{inspect(r)}")
        {:noreply, assign(socket, error: "#{k}: #{inspect(r)}")}
    end
  end

  # Issue #222: the preview is always of what Start would run in THIS flow: the
  # chosen spec, or the chosen recipe's own spec.
  defp chosen_spec(%{flow: :spec, selected_spec_id: id}) when is_binary(id),
    do: AgentRegistry.fetch_spec(id)

  defp chosen_spec(%{flow: :recipe, selected_recipe: slug}) when is_binary(slug) do
    with {:ok, %{spec: spec}} <- RecipeSpec.register(slug), do: {:ok, spec}
  end

  defp chosen_spec(_), do: :none

  defp refresh_preview(%{assigns: %{selected_world_id: world_id}} = socket)
       when not is_nil(world_id) do
    with {:ok, spec} <- chosen_spec(socket.assigns),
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
        extra_actions: Keyword.get(agent_opts, :extra_actions, [])
      }

      assign(socket, compile_preview: preview)
    else
      :none ->
        assign(socket, compile_preview: nil)

      {:error, reason} ->
        assign(socket, compile_preview: %{status: :error, reason: reason})

      :error ->
        assign(socket, compile_preview: %{status: :error, reason: :unknown_spec})

      nil ->
        assign(socket, compile_preview: %{status: :error, reason: :unknown_world})
    end
  end

  defp refresh_preview(socket), do: assign(socket, compile_preview: nil)

  defp maybe_run_preflight(socket) do
    cond do
      socket.assigns.flow == :attach and is_binary(socket.assigns.selected_agent_id) and
          not is_nil(socket.assigns.selected_world_id) ->
        assign(socket,
          preflight:
            Episode.check_compatibility(
              socket.assigns.selected_agent_id,
              socket.assigns.selected_world_id
            )
        )

      true ->
        assign(socket, preflight: nil)
    end
  end

  defp humanise({:unknown_agent, _}), do: "Selected agent is not registered."

  defp humanise({:agent_not_running, _}),
    do: "This agent is stopped. Restart it from its Studio page first."

  defp humanise({:agent_busy, _}),
    do: "This agent is busy computing and did not answer. Try again in a moment."

  defp humanise(:already_attached),
    do: "Another run is using this agent. Stop or detach that run first."

  defp humanise({:structure, %{reason: :check_failed, error: error}}),
    do:
      "Could not check that the agent was built for this maze's wall layout " <>
        "(#{error}), so it was not attached."

  defp humanise({:structure, _}),
    do: "The agent was built for a maze with a different wall layout."

  defp humanise({:unknown_world, _}), do: "World is not registered."

  defp humanise({:world_not_observable, _}),
    do: "Studio cannot run this world: it offers no observation to start from."

  defp humanise({:dims, %{agent: a, world: w}}),
    do: "Dim mismatch. Agent: #{inspect(a)}. World: #{inspect(w)}."

  defp humanise({:invalid_state, s}), do: "Agent is in invalid state #{inspect(s)}."
  defp humanise(other), do: inspect(other)

  # -- Render ---------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/studio"}>&larr; Studio</.link></p>
    <h1>New run</h1>
    <p style="color:#9cb0d6;max-width:900px;">
      Three ways to start a run.  All three land on the live episode viewer
      (<code class="inline">/studio/run/:session_id</code>) with full maze,
      belief heatmap, policy bars, and trajectory overlay -- the same visuals
      as <.link navigate={~p"/labs"}>/labs</.link>.
    </p>

    <div class="card" role="group" aria-label="How to start the run">
      <button
        :for={{flow, label} <- [
          attach: "1. Attach existing agent",
          spec: "2. Instantiate from spec",
          recipe: "3. Build from cookbook recipe"
        ]}
        phx-click="set_flow"
        phx-value-flow={flow}
        aria-pressed={to_string(@flow == flow)}
        class={["btn", @flow == flow && "primary"]}
      >
        <%= label %>
      </button>
    </div>

    <div id="studio-new-error" role="alert">
      <div :if={@error} class="card" style="border-color:#fb7185;background:#2a1619;">
        <p style="color:#fb7185;margin:0;"><%= @error %></p>
      </div>
    </div>

    <div class="grid-2">
      <div>
        <%= case @flow do %>
          <% :attach -> %>
            <div class="card">
              <h2>1. Pick tracked agent</h2>
              <%= if @agents == [] do %>
                <p style="color:#9cb0d6;">
                  No tracked agents yet.  Use "Instantiate from spec" or "Build from recipe"
                  first, or see <.link navigate={~p"/builder/new"}>the Builder</.link>.
                </p>
              <% else %>
                <form id="studio-new-select-agent" phx-change="select_agent">
                  <label for="studio-agent">Tracked agent</label>
                  <select id="studio-agent" name="agent_id">
                    <option value="">(select)</option>
                    <%= for a <- @agents do %>
                      <option value={a.agent_id} selected={a.agent_id == @selected_agent_id}>
                        <%= (a.name || a.agent_id) %> &middot; <%= a.spec_id %>
                      </option>
                    <% end %>
                  </select>
                </form>
              <% end %>
              <p :if={@stopped_agents != []} style="font-size:12px;color:#9cb0d6;margin-top:8px;">
                Stopped agents cannot be attached. Restart one first:
                <%= for a <- @stopped_agents do %>
                  <.link navigate={~p"/studio/agents/#{a.agent_id}"}><%= a.name || a.agent_id %></.link>
                <% end %>
              </p>
            </div>

          <% :spec -> %>
            <div class="card">
              <h2>1. Pick agent spec</h2>
              <form id="studio-new-select-spec" phx-change="select_spec">
                <label for="studio-spec">Agent spec</label>
                <select id="studio-spec" name="spec_id">
                  <option value="">(select)</option>
                  <%= for s <- @specs do %>
                    <option value={s.id} selected={s.id == @selected_spec_id}>
                      <%= spec_label(s) %>
                    </option>
                  <% end %>
                </select>
              </form>
            </div>

          <% :recipe -> %>
            <div class="card">
              <h2>1. Pick cookbook recipe</h2>
              <form id="studio-new-select-recipe" phx-change="select_recipe">
                <label for="studio-recipe">Recipe</label>
                <select id="studio-recipe" name="recipe">
                  <option value="">(select)</option>
                  <%= for r <- @recipes do %>
                    <option value={r["slug"]} selected={r["slug"] == @selected_recipe}>
                      L<%= r["level"] %> &middot; <%= r["title"] %>
                    </option>
                  <% end %>
                </select>
              </form>
            </div>
        <% end %>

        <div class="card">
          <h2>2. Pick world</h2>
          <form id="studio-new-select-world" phx-change="select_world">
            <label for="studio-world">World</label>
            <select id="studio-world" name="world_id">
              <option value="">(select)</option>
              <%= for m <- @mazes do %>
                <option value={Atom.to_string(m.id)} selected={m.id == @selected_world_id}>
                  <%= m.name %>
                </option>
              <% end %>
            </select>
          </form>
        </div>

        <%= if @flow != :attach do %>
          <div class="card" role="status">
            <h2>3. Compilation preview</h2>
            <%= case @compile_preview do %>
              <% %{status: :ok} = p -> %>
                <p>
                  <strong>Spec:</strong> <code class="inline"><%= p.spec.id %></code>
                  &middot; archetype <code class="inline"><%= p.spec.archetype_id %></code>
                </p>
                <p>
                  <strong>World:</strong> <%= p.maze.name %>
                  &middot; <%= p.maze.width %>&times;<%= p.maze.height %> tiles
                </p>
                <p>
                  <strong>Bundle dims:</strong>
                  n_states=<%= p.dims.n_states %>, n_obs=<%= p.dims.n_obs %>
                </p>
                <p>
                  <strong>Planner:</strong>
                  <span class={"tag " <> planner_tag(p.planner)}><%= p.planner %></span>
                  <%= if p.extra_actions != [] do %>
                    &middot; <strong>learners:</strong>
                    <%= for m <- p.extra_actions do %>
                      <span class="tag verified">
                        <%= inspect(m) |> String.replace("Elixir.", "") %>
                      </span>
                    <% end %>
                  <% end %>
                </p>

              <% %{status: :error, reason: reason} -> %>
                <p style="color:#fb7185;">
                  <%= "Cannot run: " <> WorkbenchWeb.SpecErrors.describe(reason) %>
                </p>

              <% _ -> %>
                <p style="color:#9cb0d6;">Pick a spec and a world.</p>
            <% end %>
          </div>
        <% else %>
          <div class="card" role="status">
            <h2>3. Compatibility preflight</h2>
            <%= case @preflight do %>
              <% :ok -> %>
                <p style="color:#5eead4;">
                  &check; Preflight OK -- agent bundle matches world dims.
                </p>

              <% {:error, reason} -> %>
                <p style="color:#fb7185;">
                  &#x2717; <%= humanise(reason) %>
                </p>

              <% _ -> %>
                <p style="color:#9cb0d6;">Pick an agent and a world.</p>
            <% end %>
          </div>
        <% end %>

        <div class="card">
          <h2>4. Start</h2>
          <%= case @flow do %>
            <% :attach -> %>
              <button class="btn primary" phx-click="start_attach"
                      disabled={@preflight != :ok or is_nil(@selected_agent_id) or is_nil(@selected_world_id)}>
                Attach + run &rarr;
              </button>

            <% :spec -> %>
              <button class="btn primary" phx-click="start_from_spec"
                      disabled={not match?(%{status: :ok}, @compile_preview)}>
                Instantiate + run &rarr;
              </button>

            <% :recipe -> %>
              <button class="btn primary" phx-click="start_from_recipe"
                      disabled={not match?(%{status: :ok}, @compile_preview) or is_nil(@selected_recipe)}>
                Build from recipe + run &rarr;
              </button>
          <% end %>
        </div>
      </div>

      <div>
        <div class="card">
          <h2>Studio vs. Labs</h2>
          <p style="font-size:13px;color:#9cb0d6;">
            <strong>Labs</strong> (<.link navigate={~p"/labs"}>/labs</.link>) is the stable
            "fresh agent + fresh world per click" runner.  Studio does everything Labs does
            plus:
          </p>
          <ul style="font-size:13px;">
            <li>Attach an already-running agent to a world it fits (the picker lists the mazes; <%= WorkbenchWeb.StudioWorlds.sentence() %>)</li>
            <li>Tracked agent lifecycle (live / stopped / archived / trashed)</li>
            <li>Soft-delete to trash + Restore + Empty trash</li>
            <li>Per-agent panel with full metadata + transitions</li>
          </ul>
        </div>
      </div>
    </div>
    """
  end

  # -- View helpers (parity with LabsLive.Run) ------------------------------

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
end
