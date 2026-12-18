defmodule WorkbenchWeb.GuideLive.Examples do
  @moduledoc """
  Catalogue of the five prebuilt examples — a maze-based Active Inference
  capability gradient.

  Each example is a saved `WorldModels.Spec` seeded into Mnesia at boot and
  deployable with one click.
  """
  use WorkbenchWeb, :live_view

  alias WorkbenchWeb.GuideLive.ExampleCatalog

  @impl true
  def mount(params, _session, socket) do
    slug = params["slug"]

    socket =
      socket
      |> assign(
        page_title: "Examples",
        slug: slug,
        examples: ExampleCatalog.all(),
        qwen_page_type: :guide,
        qwen_page_key: "examples" <> if(slug, do: "/" <> slug, else: ""),
        qwen_page_title: "Examples" <> if(slug, do: " · " <> slug, else: "")
      )

    {:ok, socket}
  end

  @impl true
  def render(%{slug: nil} = assigns) do
    ~H"""
    <h1>Five prebuilt Active Inference examples</h1>
    <p style="color:#9cb0d6;max-width:780px;">
      All five run inside the maze family of worlds — chosen to teach a progression
      of capabilities. Every block is a real JIDO action, skill, or agent; every
      signal is traced in Glass back to the book equation that produced it.
      <strong>The agents use no language model.</strong>
    </p>

    <table>
      <thead>
        <tr>
          <th style="width:120px;">Level</th>
          <th>Name</th>
          <th>World</th>
          <th>Teaches</th>
          <th></th>
        </tr>
      </thead>
      <tbody>
        <%= for ex <- @examples do %>
          <tr>
            <td><span class="tag verified"><%= ex.level %></span></td>
            <td><strong><%= ex.name %></strong></td>
            <td><code class="inline"><%= ex.world %></code></td>
            <td><%= ex.teaches %></td>
            <td style="white-space: nowrap;">
              <.link navigate={~p"/guide/examples/#{ex.slug}"} class="btn">Walkthrough</.link>
              <%= if ex.spec_id do %>
                <.link
                  navigate={~p"/labs/run?spec_id=#{ex.spec_id}&world_id=#{ex.world}"}
                  class="btn primary">
                  Run it →
                </.link>
              <% end %>
            </td>
          </tr>
        <% end %>
      </tbody>
    </table>

    <div class="card">
      <h3>The gradient</h3>
      <ol>
        <li><strong>L1 Hello POMDP</strong> — the core Perceive→Plan→Act loop on the smallest maze.</li>
        <li><strong>L2 Epistemic explorer</strong> — zero-pragmatic preference; agent seeks information.</li>
        <li><strong>L3 Sophisticated planner</strong> — deep policy search with a beam, tried on a maze that traps greedy planning.</li>
        <li><strong>L4 Dirichlet learner</strong> — the agent <em>updates its world model</em> (A and B) online (eq 7.10).</li>
        <li :if={WorldModels.Spec.TwoLevelRelease.two_level?()}><strong>L5 Two-level agent</strong> — one agent whose model has two levels; the region level's prediction sets the tile level's preference for the next region.</li>
        <li :if={not WorldModels.Spec.TwoLevelRelease.two_level?()}><strong>L5 Hierarchical composition</strong> — the design of a meta-agent that sets the preferences of a sub-agent; Labs and Studio run its lower level.</li>
      </ol>
    </div>
    """
  end

  def render(%{slug: _} = assigns) do
    assigns = assign(assigns, :example, ExampleCatalog.fetch(assigns.slug))

    ~H"""
    <p><.link navigate={~p"/guide/examples"}>← All examples</.link></p>
    <%= if @example do %>
      <h1><%= @example.level %> · <%= @example.name %></h1>
      <p style="color:#9cb0d6;"><%= @example.tagline %></p>

      <div class="grid-2">
        <div class="card">
          <h3>World</h3>
          <p><code class="inline"><%= @example.world %></code></p>
          <p><%= @example.world_note %></p>
        </div>

        <div class="card">
          <h3>Blocks used</h3>
          <ul>
            <%= for block <- @example.blocks do %>
              <li><code class="inline"><%= block %></code></li>
            <% end %>
          </ul>
        </div>
      </div>

      <div class="card">
        <h3>What it teaches</h3>
        <p><%= @example.teaches %></p>
        <%= if @example.equations != [] do %>
          <p><strong>Grounded in equations:</strong></p>
          <ul>
            <%= for eq <- @example.equations do %>
              <li><.link navigate={~p"/equations/#{eq}"}><code class="inline"><%= eq %></code></.link></li>
            <% end %>
          </ul>
        <% end %>
      </div>

      <div class="card">
        <h3>Run this agent</h3>
        <%= if @example.spec_id do %>
          <p>Pick a maze to run this spec against — the <code class="inline">SpecCompiler</code>
          will adapt the bundle to the world you choose:</p>
          <div style="display:flex;gap:8px;flex-wrap:wrap;">
            <%= for world_id <- offered_mazes(@example) do %>
              <.link
                navigate={~p"/labs/run?spec_id=#{@example.spec_id}&world_id=#{world_id}"}
                class={"btn " <> if world_id == @example.world, do: "primary", else: ""}>
                <%= world_id %>
              </.link>
            <% end %>
          </div>
          <p :if={refused_mazes(@example) != []} style="margin-top: 10px;color:#9cb0d6;">
            Not offered: <%= Enum.join(refused_mazes(@example), ", ") %>.
            <%= WorkbenchWeb.SpecErrors.text({:two_level_unsupported, :cue_maze}) %>
          </p>
          <p style="margin-top: 10px;">
            Or inspect the composition in the Builder:
            <.link navigate={~p"/builder/#{@example.spec_id}"} class="btn">Open in Builder →</.link>
          </p>
        <% else %>
          <span class="tag uncertain">seeded spec coming online</span> —
          this example is wired in the runtime but its seed spec will
          land with the block library.
        <% end %>
      </div>
    <% else %>
      <h1>Unknown example</h1>
      <p>See <.link navigate={~p"/guide/examples"}>the catalogue</.link>.</p>
    <% end %>
    """
  end

  # The mazes this example's spec can be run in, and those its compiler refuses. A
  # two-level spec (the L5 example while `WorldModels.Spec.TwoLevelRelease` is at
  # `:two_level`) is refused in a maze with a hidden context, by the same rule
  # `WorkbenchWeb.SpecCompiler` applies; the page does not offer a run that cannot start.
  defp offered_mazes(example), do: example |> split_mazes() |> elem(0)
  defp refused_mazes(example), do: example |> split_mazes() |> elem(1)

  defp split_mazes(%{spec_id: spec_id}) do
    spec = spec_id && WorldModels.Seeds.Examples.fetch(spec_id)
    two_level? = spec != nil and WorkbenchWeb.SpecCompiler.two_level?(spec)

    {offered, refused} =
      Enum.split_with(WorldPlane.Worlds.all(), fn maze ->
        not (two_level? and maze.cue_tile != nil)
      end)

    {Enum.map(offered, &Atom.to_string(&1.id)), Enum.map(refused, &Atom.to_string(&1.id))}
  end
end
