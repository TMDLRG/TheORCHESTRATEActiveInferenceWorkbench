defmodule WorkbenchWeb.CookbookLive.Index do
  @moduledoc """
  Cookbook landing — filterable grid of every recipe loaded by
  `WorkbenchWeb.Cookbook.Loader`.  D3 (plan).

  Recipes whose actions are part of the episode loop run end-to-end on native
  Jido with their own configuration (`Cookbook.RecipeSpec`); the others are
  worked examples and are marked as such.
  """
  use WorkbenchWeb, :live_view

  alias WorkbenchWeb.Components.LevelBadge
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}

  @impl true
  def mount(_params, _session, socket) do
    recipes = Loader.list()
    all_tags = recipes |> Enum.flat_map(&(&1["tags"] || [])) |> Enum.uniq() |> Enum.sort()
    runnable = for r <- recipes, RecipeSpec.runnable(r) == :ok, into: MapSet.new(), do: r["slug"]

    {:ok,
     socket
     |> assign(
       page_title: "Cookbook",
       level_filter: nil,
       tag_filter: nil,
       recipes: recipes,
       total: length(recipes),
       runnable: runnable,
       all_tags: all_tags,
       qwen_page_type: :cookbook_index,
       qwen_page_key: nil,
       qwen_page_title: "Cookbook"
     )}
  end

  @impl true
  def handle_event("filter_level", %{"level" => ""}, socket),
    do: {:noreply, socket |> assign(level_filter: nil) |> refresh()}

  def handle_event("filter_level", %{"level" => lvl}, socket) do
    # Issues #137, #225: only 1..5 is a level; anything else is ignored.
    case WorkbenchWeb.Params.int_in_range(lvl, 1, 5) do
      {:ok, n} -> {:noreply, socket |> assign(level_filter: n) |> refresh()}
      :error -> {:noreply, socket}
    end
  end

  def handle_event("filter_tag", %{"tag" => ""}, socket),
    do: {:noreply, socket |> assign(tag_filter: nil) |> refresh()}

  def handle_event("filter_tag", %{"tag" => tag}, socket) when is_binary(tag) do
    {:noreply, socket |> assign(tag_filter: tag) |> refresh()}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp refresh(socket) do
    recipes =
      Loader.list()
      |> maybe_filter_level(socket.assigns.level_filter)
      |> maybe_filter_tag(socket.assigns.tag_filter)

    assign(socket, recipes: recipes)
  end

  defp maybe_filter_level(list, nil), do: list
  defp maybe_filter_level(list, l), do: Enum.filter(list, &(Map.get(&1, "level") == l))

  defp maybe_filter_tag(list, nil), do: list
  defp maybe_filter_tag(list, tag), do: Enum.filter(list, fn r -> tag in (r["tags"] || []) end)

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Cookbook</h1>
    <p style="color:#9cb0d6;max-width:900px;">
      <%= @total %> Active Inference recipes.  <%= MapSet.size(@runnable) %> of them run on native
      Jido agents with the settings printed on the card -- in
      <.link navigate={~p"/builder/new"}>the Builder</.link>,
      <.link navigate={~p"/labs"}>Labs</.link> or Studio.  The others are worked examples of
      maths that has no maze episode.  Every recipe has its equation, four explanations
      (kid / real / equation / derivation) and an AI-UMM level.
    </p>

    <div class="card" style="background:#0f1730;border-color:#1e2a48;">
      <form id="cookbook-index-filter-level" phx-change="filter_level" style="display:inline-block;margin-right:16px;">
        <label for="cookbook-level">AI-UMM level</label>
        <select id="cookbook-level" name="level">
          <option value="">All levels</option>
          <option value="1" selected={@level_filter == 1}>1 -- Skeptical Supervisor</option>
          <option value="2" selected={@level_filter == 2}>2 -- Quality Controller</option>
          <option value="3" selected={@level_filter == 3}>3 -- Team Lead</option>
          <option value="4" selected={@level_filter == 4}>4 -- Strategic Director</option>
          <option value="5" selected={@level_filter == 5}>5 -- Amplified Human</option>
        </select>
      </form>

      <form id="cookbook-index-filter-tag" phx-change="filter_tag" style="display:inline-block;">
        <label for="cookbook-tag">Tag</label>
        <select id="cookbook-tag" name="tag">
          <option value="">All tags</option>
          <%= for t <- @all_tags do %>
            <option value={t} selected={@tag_filter == t}><%= t %></option>
          <% end %>
        </select>
      </form>
    </div>

    <%= if @recipes == [] do %>
      <div class="card">
        <p>No recipes match the current filters.</p>
      </div>
    <% end %>

    <div class="grid-3">
      <%= for r <- @recipes do %>
        <div class="card">
          <h3 style="margin:0 0 4px;"><%= r["title"] %></h3>
          <p style="color:#9cb0d6;margin:0 0 6px;font-size:12px;">
            <LevelBadge.level_badge level={r["level"]} /> · <%= r["minutes"] %>min ·
            <%= if r["slug"] in @runnable, do: "runnable", else: "worked example" %>
          </p>
          <p style="margin:6px 0;">
            <%= for tag <- (r["tags"] || []) do %>
              <span class="tag general"><%= tag %></span>
            <% end %>
          </p>
          <p style="font-size:13px;color:#cbd5e1;">
            <%= short_excerpt(r) %>
          </p>
          <.link navigate={~p"/cookbook/#{r["slug"]}"} class="btn primary">Open recipe →</.link>
        </div>
      <% end %>
    </div>
    """
  end

  defp short_excerpt(recipe) do
    recipe
    |> Map.get("audiences", %{})
    |> Map.get("real", "")
    |> String.slice(0, 140)
  end
end
