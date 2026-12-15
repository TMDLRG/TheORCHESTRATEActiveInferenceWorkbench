defmodule WorkbenchWeb.CookbookLive.Show do
  @moduledoc """
  Cookbook recipe detail page.  D4 (plan).

  Renders title, level badge, math block (LaTeX typeset by KaTeX in the browser;
  the source text stays if it cannot load), four-audience tabs, Run buttons,
  cross-refs, credits, and the authoring-time ORCHESTRATE block.

  The Run buttons run the recipe's own configuration
  (`WorkbenchWeb.Cookbook.RecipeSpec`). A recipe about an action outside the
  episode loop has none, and says why.
  """
  use WorkbenchWeb, :live_view

  alias WorkbenchWeb.Components.LevelBadge
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec, Refs}
  alias WorkbenchWeb.PathPrefs

  @impl true
  def mount(%{"slug" => slug}, session, socket) do
    recipe = Loader.get(slug) || raise WorkbenchWeb.NotFoundError, "no recipe #{slug}"

    {:ok,
     assign(socket,
       recipe: recipe,
       slug: slug,
       run: RecipeSpec.from_recipe(recipe),
       refs: Refs.for_recipe(recipe),
       path: PathPrefs.resolve(socket.assigns[:owner_id], session["suite_path"]),
       page_title: recipe["title"] || slug,
       qwen_page_type: :cookbook_recipe,
       qwen_page_key: slug,
       qwen_page_title: recipe["title"] || slug
     )}
  end

  @impl true
  def handle_event("set_path", %{"path" => p}, socket)
      when p in ~w(kid real equation derivation) do
    PathPrefs.put(socket.assigns[:owner_id], p)

    {:noreply,
     socket
     |> push_event("suite_set_cookie", %{name: "suite_path", value: p})
     |> push_event("suite_chip_update", %{label: WorkbenchWeb.LearningCatalog.path_label(p)})
     |> assign(path: p)}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/cookbook"}>&larr; Cookbook</.link></p>
    <h1><%= @recipe["title"] %></h1>
    <p style="color:#9cb0d6;">
      <LevelBadge.level_badge level={@recipe["level"]} /> &middot; <%= @recipe["minutes"] %>min
      <%= for tag <- (@recipe["tags"] || []) do %>
        <span class="tag general" style="margin-left:6px;"><%= tag %></span>
      <% end %>
    </p>

    <div class="card" style="border-color:#b3863a;">
      <%= case @run do %>
        <% {:ok, %{world: world}} -> %>
          <h2 style="margin-top:0;">Run this recipe</h2>
          <p>
            <a href={"/builder/new?recipe=#{@slug}"} class="btn primary">Open in Builder &rarr;</a>
            &nbsp;
            <a href={"/labs?recipe=#{@slug}&world=#{world}"} class="btn primary">Open in Labs &rarr;</a>
            &nbsp;
            <a href={"/studio/run_recipe?recipe=#{@slug}&world=#{world}"} class="btn primary">Run in Studio &rarr;</a>
          </p>
          <p style="font-size:12px;color:#9cb0d6;margin:6px 0 0;">
            All three use this recipe's own horizon, depth, preference, planner and learners.
            <strong>Builder</strong> opens its spec on the canvas, so you can change it and save your own copy.
            <strong>Labs</strong> selects the recipe and its world; press "Create agent + world" there.
            <strong>Studio</strong> asks for confirmation, then starts a tracked agent in the world.
          </p>
        <% {:error, why} -> %>
          <h2 style="margin-top:0;">No run for this recipe</h2>
          <p><%= why %></p>
      <% end %>
      <p style="font-size:13px;margin-top:10px;">
        <strong>Expected outcome:</strong> <%= runtime_field(@recipe, "expected_outcome") %>
      </p>
    </div>

    <div class="card">
      <h2>Math</h2>
      <pre id="recipe-math" class="mono" phx-hook="Math" phx-update="ignore"><%= math_latex(@recipe) %></pre>
      <%= if symbols = math_symbols(@recipe) do %>
        <table>
          <thead><tr><th>Symbol</th><th>Meaning</th></tr></thead>
          <tbody>
            <%= for {sym, gloss} <- symbols do %>
              <tr><td><code class="inline"><%= sym %></code></td><td><%= gloss %></td></tr>
            <% end %>
          </tbody>
        </table>
      <% end %>
    </div>

    <div class="card">
      <h2>Explain it at my level</h2>
      <p>
        <%= for p <- ~w(kid real equation derivation) do %>
          <button phx-click="set_path" phx-value-path={p} aria-pressed={to_string(@path == p)}
                  class={"btn #{if @path == p, do: "primary"}"}
                  style="margin-right:6px;">
            <%= path_label(p) %>
          </button>
        <% end %>
      </p>
      <p role="status" style="margin-top:12px;white-space:pre-wrap;"><%= audience_text(@recipe, @path) %></p>
    </div>

    <div class="grid-2">
      <div class="card">
        <h2>Runtime</h2>
        <ul>
          <li><strong>Agent:</strong> <code class="inline"><%= runtime_field(@recipe, "agent_module") %></code></li>
          <li><strong>World:</strong> <code class="inline"><%= runtime_field(@recipe, "world") %></code></li>
          <li><strong>Horizon:</strong> <%= runtime_field(@recipe, "horizon") %></li>
          <li><strong>Policy depth:</strong> <%= runtime_field(@recipe, "policy_depth") %></li>
          <li :if={get_in(@recipe, ["runtime", "lookahead"])}>
            <strong>Look-ahead beyond the plan:</strong> <%= runtime_field(@recipe, "lookahead") %>
          </li>
          <li><strong>Preference strength:</strong> <%= runtime_field(@recipe, "preference_strength") %></li>
          <li><strong>Actions used:</strong> <%= comma(runtime_field(@recipe, "actions_used")) %></li>
          <li><strong>Maths skills it illustrates:</strong> <%= comma(runtime_field(@recipe, "skills_used")) %></li>
        </ul>
      </div>

      <div class="card">
        <h2>Cross-references</h2>
        <ul>
          <%= for {kind, refs} <- [Equations: @refs.equations, Sessions: @refs.sessions, Figures: @refs.figures, Labs: @refs.labs], refs != [] do %>
            <li>
              <strong><%= kind %>:</strong>
              <ul>
                <li :for={ref <- refs}>
                  <a :if={ref.path} href={ref.path}><%= ref.label %></a>
                  <span :if={!ref.path}><%= ref.label %></span>
                </li>
              </ul>
            </li>
          <% end %>
        </ul>
      </div>
    </div>

    <div class="card">
      <h2>Authored with ORCHESTRATE</h2>
      <p style="color:#9cb0d6;font-size:12px;">
        Every recipe card is itself shaped by THE ORCHESTRATE METHOD™ (Polzin, 2025).
      </p>
      <dl>
        <dt><strong>Objective (O/SMART):</strong></dt>
        <dd><%= orchestrate_field(@recipe, "objective") %></dd>
        <dt><strong>Role (R/PRO):</strong></dt>
        <dd><%= orchestrate_field(@recipe, "role") %></dd>
        <dt><strong>Context (C/WORLD):</strong></dt>
        <dd><%= orchestrate_field(@recipe, "context") %></dd>
      </dl>
    </div>

    <div class="card">
      <h2>Credits</h2>
      <ul>
        <%= for c <- (@recipe["credits"] || []) do %>
          <li><%= c %></li>
        <% end %>
      </ul>
    </div>
    """
  end

  # -- helpers --------------------------------------------------------------

  defp runtime_field(r, k), do: (r["runtime"] || %{})[k]
  defp orchestrate_field(r, k), do: (r["orchestrate"] || %{})[k]

  defp math_latex(r), do: (r["math"] || %{})["latex"] || ""

  defp math_symbols(r) do
    case (r["math"] || %{})["symbols"] do
      m when is_map(m) and map_size(m) > 0 -> Enum.sort(m)
      _ -> nil
    end
  end

  defp audience_text(r, path), do: (r["audiences"] || %{})[path] || ""

  defp path_label("kid"), do: "Kid (Story)"
  defp path_label("real"), do: "Real-World"
  defp path_label("equation"), do: "Equation"
  defp path_label("derivation"), do: "Derivation"

  defp comma(nil), do: "(none)"
  defp comma(list) when is_list(list), do: Enum.join(list, ", ")
  defp comma(other), do: to_string(other)
end
