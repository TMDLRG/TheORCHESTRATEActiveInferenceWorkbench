defmodule WorkbenchWeb.StudioController do
  @moduledoc """
  Direct HTTP entry points for Studio -- bypasses LiveView event wiring
  for one-shot "Run this recipe in Studio" links from the cookbook.

  The LV (`StudioLive.New`) remains the interactive picker for the
  Attach / Spec / Recipe flows.  This controller is the cookbook-direct
  shortcut: `GET /studio/run_recipe?recipe=<slug>&world=<id>` shows a
  confirmation page (no side effects); its CSRF-protected form `POST`s to the
  same path, which spawns a tracked agent, attaches it to the world and
  redirects to the live run page. (A state-changing GET could be triggered
  by any third-party page, e.g. `<img src=...>`; issue #29.)
  """
  use WorkbenchWeb, :controller

  require Logger

  alias AgentPlane.{Instance, Runtime}
  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec}
  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldPlane.{Maze, Worlds}

  @doc "GET: confirmation page only. Starts nothing."
  def confirm_recipe(conn, %{"recipe" => slug} = params) when is_binary(slug) do
    with {:ok, %{world: recipe_world}} <- RecipeSpec.build(slug),
         {:ok, world_id} <- resolve_world(params["world"] || recipe_world) do
      esc = fn v ->
        v |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      end

      html = """
      <!DOCTYPE html>
      <html><head><meta charset="utf-8"/><title>Run recipe in Studio</title>
      <style>body{background:#0b1020;color:#e8ecf1;font-family:ui-monospace,Menlo,monospace;padding:40px 20px;max-width:680px;margin:auto}
      button{padding:10px 16px;border-radius:6px;background:#b3863a;color:#1b1410;font-weight:700;border:0;cursor:pointer}
      a{color:#9cb0d6}</style></head><body>
      <h1>Run this recipe in Studio?</h1>
      <p>Recipe <code>#{esc.(slug)}</code> on world <code>#{esc.(world_id)}</code>.</p>
      <form method="post" action="/studio/run_recipe">
        <input type="hidden" name="_csrf_token" value="#{esc.(Plug.CSRFProtection.get_csrf_token())}"/>
        <input type="hidden" name="recipe" value="#{esc.(slug)}"/>
        <input type="hidden" name="world" value="#{esc.(world_id)}"/>
        <button type="submit">Run</button> <a href="/cookbook/#{esc.(URI.encode_www_form(slug))}">Cancel</a>
      </form></body></html>
      """

      conn |> put_resp_content_type("text/html") |> send_resp(200, html)
    else
      {:error, why} ->
        # A known recipe without an episode run is not "not found".
        if Loader.get(slug),
          do: conn |> put_status(422) |> text("This recipe cannot run in Studio: #{why}"),
          else: conn |> put_status(404) |> text("Unknown recipe or world")

      :error ->
        conn |> put_status(404) |> text("Unknown recipe or world")
    end
  end

  def confirm_recipe(conn, _params), do: conn |> put_status(400) |> text("recipe required")

  # Worlds come from the catalogue, never from String.to_atom/1 on input.
  defp resolve_world(w) when is_binary(w) do
    case WorkbenchWeb.SafeAtom.existing(w) do
      id when is_atom(id) and not is_nil(id) -> if Worlds.fetch(id), do: {:ok, id}, else: :error
      _ -> :error
    end
  end

  # A recipe's own world, already looked up in the catalogue.
  defp resolve_world(id) when is_atom(id) and not is_nil(id), do: {:ok, id}
  defp resolve_world(_), do: :error

  @doc "POST: start the run (CSRF-protected by the :browser pipeline)."
  def run_recipe(conn, %{"recipe" => slug} = params) when is_binary(slug) do
    if Loader.get(slug),
      do: do_run_recipe(conn, slug, params),
      else: conn |> put_flash(:error, "Unknown recipe.") |> redirect(to: ~p"/cookbook")
  end

  def run_recipe(conn, _params), do: conn |> put_status(400) |> text("recipe required")

  defp do_run_recipe(conn, slug, params) do
    with {:ok, %{spec: spec, world: recipe_world}} <- RecipeSpec.register(slug),
         {:ok, world_id} <- resolve_world(params["world"] || recipe_world),
         spec_id = spec.id,
         %Maze{} = maze <- Worlds.fetch(world_id),
         :ok <- SpecCompiler.validate(spec),
         {:ok, blanket} <- SpecCompiler.agent_blanket(spec, maze),
         {:ok, bundle, _agent_opts} <- SpecCompiler.compile(spec, maze),
         goal_idx = SpecCompiler.goal_idx(maze),
         agent_id = rand_agent_id(),
         {:ok, %Instance{}, _pid} <-
           Runtime.start_tracked_agent(
             %{
               agent_id: agent_id,
               spec_id: spec_id,
               bundle: bundle,
               blanket: blanket,
               goal_idx: goal_idx
             },
             source: :cookbook,
             recipe_slug: slug,
             world_id: world_id,
             name: "cookbook: #{slug}"
           ),
         :ok <- WorkbenchWeb.RunOwners.claim_agent(agent_id, conn.assigns[:owner_id]),
         {:ok, _ep_pid, session_id} <-
           Episode.attach(
             [
               agent_id: agent_id,
               world_id: world_id,
               max_steps: Episode.max_steps(maze)
             ] ++ Episode.planner_opts(spec_id, maze)
           ) do
      :ok = WorkbenchWeb.RunOwners.claim(session_id, conn.assigns[:owner_id])
      redirect(conn, to: ~p"/studio/run/#{session_id}")
    else
      {:error, reason} when is_binary(reason) ->
        conn
        |> put_flash(:error, "This recipe cannot run in Studio: #{reason}")
        |> redirect(to: ~p"/cookbook/#{slug}")

      {:error, reason} ->
        Logger.warning("[studio.run_recipe] error: #{inspect(reason)}")

        conn
        |> put_flash(
          :error,
          "Could not start Studio run: " <> WorkbenchWeb.SpecErrors.describe(reason)
        )
        |> redirect(to: ~p"/cookbook/#{slug}")

      :error ->
        conn
        |> put_flash(:error, "Unknown world for recipe #{slug}.")
        |> redirect(to: ~p"/cookbook/#{slug}")

      other ->
        Logger.warning("[studio.run_recipe] fallthrough: #{inspect(other)}")

        conn
        |> put_flash(:error, "Unexpected error starting run.")
        |> redirect(to: ~p"/cookbook/#{slug}")
    end
  end

  defp rand_agent_id do
    "agent-cookbook-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
  end
end
