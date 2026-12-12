defmodule WorkbenchWeb.StudioWorlds do
  @moduledoc """
  What a Studio episode can run, derived from `WorldPlane.WorldRegistry` so the pages,
  the Qwen prompt and the README cannot drift from it (issue #114).

  `WorkbenchWeb.Episode.attach/1` runs every world the registry lists: the registered
  mazes, plus any `WorldPlane.WorldBehaviour` module configured under
  `config :world_plane, :behaviour_worlds` (none by default). The Studio *pages* (world
  picker, map view) are drawn for mazes, so a behaviour world is reachable through the
  episode runner and the API, not yet through the picker.
  """

  alias WorldPlane.{WorldRegistry, Worlds}

  @doc "Ids of the registered mazes (what the Studio picker offers)."
  @spec maze_ids() :: [atom()]
  def maze_ids, do: Enum.map(Worlds.all(), & &1.id)

  @doc "Ids of configured `WorldBehaviour` worlds the episode runner can also run."
  @spec behaviour_ids() :: [atom()]
  def behaviour_ids, do: WorldRegistry.all() -- maze_ids()

  @doc "Every world id a Studio episode can run (the registry's list)."
  @spec runnable_ids() :: [atom()]
  def runnable_ids, do: WorldRegistry.all()

  @doc "One sentence for pages and prompts."
  @spec sentence() :: String.t()
  def sentence do
    mazes = "the #{length(maze_ids())} registered mazes (#{Enum.join(maze_ids(), ", ")})"

    case behaviour_ids() do
      [] ->
        "A Studio episode runs in #{mazes}. Other WorldBehaviour worlds can be added through " <>
          "`config :world_plane, :behaviour_worlds`; none are configured, and the Studio " <>
          "pages (picker, map) are drawn for mazes."

      ids ->
        "A Studio episode runs in #{mazes} and in the configured behaviour worlds " <>
          "(#{Enum.join(ids, ", ")}); the Studio picker and map view are drawn for mazes."
    end
  end
end
