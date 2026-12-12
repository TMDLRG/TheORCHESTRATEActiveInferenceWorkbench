defmodule WorkbenchWeb.GuideLive.Technical.Architecture do
  @moduledoc """
  `/guide/technical/architecture` — plane separation, Markov blanket
  invariant, event flow, dependency graph.

  This page is hand-authored (architecture doesn't change on every
  compile), but every claim cites a real `file:line`.
  """
  use WorkbenchWeb, :live_view

  @three_planes """
   ┌────────────────────────────┐        ┌────────────────────────────┐
   │       AGENT PLANE          │        │       WORLD PLANE          │
   │ (generative model)         │        │ (generative process)       │
   │                            │        │                            │
   │ AgentPlane.Runtime         │        │ WorldPlane.Engine          │
   │ ActiveInferenceAgent       │        │ Maze, Worlds               │
   │ Actions (Perceive/Plan/    │        │ ObservationEncoder         │
   │   Act/Step/Dirichlet…)     │        │                            │
   │ BundleBuilder, ObsAdapter  │        │                            │
   │ Telemetry.Bus              │        │                            │
   └──────────────┬─────────────┘        └──────────────┬─────────────┘
                  │                                     │
                  │ ActionPacket                        │ ObservationPacket
                  │                                     │
                  └──────────────┬──────────────────────┘
                                 │
                   ┌─────────────▼─────────────┐
                   │    SHARED CONTRACTS       │
                   │  (Markov blanket border)  │
                   │  Blanket + packets        │
                   └───────────────────────────┘
  """

  # Umbrella-internal dependencies, exactly as declared in each app's mix.exs
  # (`in_umbrella: true`). A test compares this map with the mix.exs files, so
  # the page cannot drift from the code again.
  @umbrella_deps %{
    active_inference_core: [],
    shared_contracts: [],
    world_models: [],
    world_plane: [:shared_contracts],
    agent_plane: [:active_inference_core, :shared_contracts, :world_models],
    composition_runtime: [:agent_plane, :shared_contracts, :world_models],
    workbench_web: [
      :active_inference_core,
      :shared_contracts,
      :world_models,
      :world_plane,
      :agent_plane,
      :composition_runtime
    ]
  }

  # Third-party deps worth showing (from `mix deps.tree`): core is NOT dependency-free.
  @external_notes %{
    active_inference_core: "jason, telemetry, nx",
    world_models: "phoenix_pubsub (+ Mnesia)"
  }

  @doc "Umbrella-internal dependency map rendered on this page (`app => [apps it depends on]`)."
  @spec umbrella_deps() :: %{atom() => [atom()]}
  def umbrella_deps, do: @umbrella_deps

  @dep_graph (for {app, deps} <- Enum.sort(@umbrella_deps) do
                ext = Map.get(@external_notes, app)

                arrow =
                  case deps do
                    [] -> "(no umbrella deps)"
                    _ -> "-> " <> Enum.map_join(Enum.sort(deps), ", ", &Atom.to_string/1)
                  end

                "  #{String.pad_trailing(Atom.to_string(app), 22)} #{arrow}" <>
                  if(ext, do: "   [external: #{ext}]", else: "")
              end)
             |> Enum.join("\n")

  @event_flow """
    Jido.AgentServer ──┐
                       ├─ :telemetry ──► AgentPlane.Telemetry.Bus ──┐
    ActiveInference-   │                 (bus.ex)                    │
       Core.Discrete-  │                                             │
       Time          ──┘                                             │
                                                                     ▼
    WorkbenchWeb.Episode ──► WorldModels.EventLog.Writer
                              1. persist batch (one Mnesia transaction)
                              2. THEN WorldModels.Bus.broadcast/1 ─► Phoenix.PubSub
                                                                       ├► GlassLive.*
                                                                       ├► WorldLive.Index
                                                                       └► LabsLive.Run
    (persist-before-broadcast: subscribers only see events already in the log)
  """

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Architecture",
       three_planes: @three_planes,
       dep_graph: @dep_graph,
       event_flow: @event_flow
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Architecture</h1>
    <p style="color:#9cb0d6;max-width:780px;">
      The workbench separates the generative <em>process</em> (world) from the generative
      <em>model</em> (agent) at the code level. The Markov blanket between them is the
      only typed channel — enforced at <code class="inline">mix.exs</code> level.
    </p>

    <div class="card">
      <h2>The three planes</h2>
      <pre style="font-size:12px;line-height:1.4;"><%= @three_planes %></pre>
      <p>
        Enforced by <code class="inline">apps/world_plane/test/plane_separation_test.exs</code> and
        <code class="inline">apps/agent_plane/test/plane_separation_test.exs</code>.
        The world plane's <code class="inline">mix.exs</code> does not depend on
        <code class="inline">:agent_plane</code> or <code class="inline">:active_inference_core</code>.
        The agent plane's <code class="inline">mix.exs</code> does not depend on <code class="inline">:world_plane</code> at runtime
        (its tests build worlds, so the dependency is declared <code class="inline">only: :test</code>).
      </p>
    </div>

    <div class="card">
      <h2>Umbrella dependency graph</h2>
      <pre style="font-size:12px;line-height:1.4;"><%= @dep_graph %></pre>
    </div>

    <div class="card">
      <h2>One episode tick</h2>
      <ol>
        <li><code class="inline">WorldPlane.Engine.current_observation/1</code> → <code class="inline">ObservationPacket</code> (event: <code class="inline">world.observation</code>)</li>
        <li><code class="inline">AgentPlane.Runtime.perceive/2</code> → <code class="inline">Actions.Perceive</code> (eq. 4.13 / B.5; event: <code class="inline">agent.perceived</code>)</li>
        <li><code class="inline">AgentPlane.Runtime.plan/1</code> → <code class="inline">Actions.Plan</code> (eq. 4.11, 4.10, 4.14 / B.9; event: <code class="inline">agent.planned</code>)</li>
        <li><code class="inline">AgentPlane.Runtime.act/1</code> → <code class="inline">Actions.Act</code> (emits <code class="inline">Jido.Signal</code> "active_inference.action" + <code class="inline">Directive.Emit</code>; event: <code class="inline">agent.action_emitted</code>)</li>
        <li><code class="inline">WorldPlane.Engine.apply_action/2</code> → next obs + terminal? (events: <code class="inline">world.observation</code> or <code class="inline">world.terminal</code>)</li>
        <li>(optional) Dirichlet A / B updates on bundle (eq. 7.10 / B.10–B.12)</li>
      </ol>
      <p>Orchestrator: <code class="inline">apps/workbench_web/lib/workbench_web/episode.ex</code>.</p>
    </div>

    <div class="card">
      <h2>Event flow</h2>
      <pre style="font-size:12px;line-height:1.4;"><%= @event_flow %></pre>
      <p>
        Topics: <code class="inline">events:global</code>, <code class="inline">events:agent:&lt;id&gt;</code>,
        <code class="inline">events:world:&lt;id&gt;</code>, <code class="inline">events:spec:&lt;id&gt;</code>.
      </p>
    </div>

    <p>
      <.link navigate={~p"/guide/technical"}>← Technical reference</.link>
    </p>
    """
  end
end
