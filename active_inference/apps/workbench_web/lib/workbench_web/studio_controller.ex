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
  alias WorkbenchWeb.{Cookbook.Loader, Episode, SpecCompiler}
  alias WorldModels.AgentRegistry
  alias WorldPlane.{Maze, Worlds}

  @doc "GET: confirmation page only. Starts nothing."
  def confirm_recipe(conn, %{"recipe" => slug} = params) when is_binary(slug) do
    with spec_id when is_binary(spec_id) <- Loader.known_spec_id_for(slug),
         {:ok, world_id} <- resolve_world(params["world"]) do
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
      _ -> conn |> put_status(404) |> text("Unknown recipe or world")
    end
  end

  def confirm_recipe(conn, _params), do: conn |> put_status(400) |> text("recipe required")

  # Worlds come from the catalogue, never from String.to_atom/1 on input.
  defp resolve_world(nil), do: {:ok, :tiny_open_goal}

  defp resolve_world(w) when is_binary(w) do
    case WorkbenchWeb.SafeAtom.existing(w) do
      id when is_atom(id) and not is_nil(id) -> if Worlds.fetch(id), do: {:ok, id}, else: :error
      _ -> :error
    end
  end

  defp resolve_world(_), do: :error

  @doc "POST: start the run (CSRF-protected by the :browser pipeline)."
  def run_recipe(conn, %{"recipe" => slug} = params) when is_binary(slug) do
    world_result = resolve_world(params["world"])

    with {:ok, world_id} <- world_result,
         spec_id when is_binary(spec_id) <- Loader.known_spec_id_for(slug),
         {:ok, spec} <- AgentRegistry.fetch_spec(spec_id),
         %Maze{} = maze <- Worlds.fetch(world_id),
         blanket = SharedContracts.Blanket.maze_default(),
         {:ok, bundle, _agent_opts} <- SpecCompiler.compile(spec, maze, blanket: blanket),
         goal_idx = bundle.dims.n_states - 1,
         agent_id = rand_agent_id(),
         {:ok, %Instance{}, _pid} <-
           Runtime.start_tracked_agent(
             %{
               agent_id: agent_id,
               spec_id: spec_id,
               bundle: bundle,
               blanket: bundle_blanket(bundle),
               goal_idx: goal_idx
             },
             source: :cookbook,
             recipe_slug: slug,
             name: "cookbook: #{slug}"
           ),
         :ok <- WorkbenchWeb.RunOwners.claim_agent(agent_id, conn.assigns[:owner_id]),
         {:ok, _ep_pid, session_id} <-
           Episode.attach(
             [
               agent_id: agent_id,
               world_id: world_id,
               max_steps: 36
             ] ++ Episode.planner_opts(spec_id, maze)
           ) do
      :ok = WorkbenchWeb.RunOwners.claim(session_id, conn.assigns[:owner_id])
      redirect(conn, to: ~p"/studio/run/#{session_id}")
    else
      {:error, reason} ->
        Logger.warning("[studio.run_recipe] error: #{inspect(reason)}")

        conn
        |> put_flash(:error, "Could not start Studio run: #{inspect(reason)}")
        |> redirect(to: ~p"/cookbook/#{slug}")

      :error ->
        conn
        |> put_flash(:error, "Unknown world for recipe #{slug}.")
        |> redirect(to: ~p"/cookbook/#{slug}")

      nil ->
        conn
        |> put_flash(:error, "Unknown world or spec for recipe #{slug}.")
        |> redirect(to: ~p"/cookbook/#{slug}")

      other ->
        Logger.warning("[studio.run_recipe] fallthrough: #{inspect(other)}")

        conn
        |> put_flash(:error, "Unexpected error starting run.")
        |> redirect(to: ~p"/cookbook/#{slug}")
    end
  end

  def run_recipe(conn, _params), do: conn |> put_status(400) |> text("recipe required")

  defp bundle_blanket(bundle) do
    Map.get(bundle, :blanket) || SharedContracts.Blanket.maze_default()
  end

  defp rand_agent_id do
    "agent-cookbook-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
  end
end
