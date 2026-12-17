defmodule WorkbenchWeb.LibreChatGrantsWatcher do
  @moduledoc """
  Background GenServer that re-runs the grant step in the seeder every
  `@poll_ms` milliseconds so newly-registered LibreChat users can use the
  shared agents and prompt groups at once — no need for the learner to
  restart the suite. They may use them, not edit them (issue #126).

  Mechanism: spawns `python tools/librechat_seed/globalize.py`, which adds
  only the ACL entries that don't yet exist, and corrects the editor rights
  that an old version of it gave to learners.  A run for a handful of users takes less
  than a second on Mongo's default indexes.

  Disable by setting `WORKSHOP_GRANTS_WATCHER=false` before `mix phx.server`.
  """
  use GenServer
  require Logger

  @poll_ms 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    if enabled?() do
      Process.send_after(self(), :tick, 5_000)
      {:ok, %{last_run: nil}}
    else
      :ignore
    end
  end

  defp enabled? do
    # Off in :test (config/test.exs): the watcher shells out to Python + Docker,
    # which unit tests must never do.
    Application.get_env(:workbench_web, :grants_watcher, true) and
      System.get_env("WORKSHOP_GRANTS_WATCHER", "true") not in ["false", "0", ""]
  end

  @impl true
  def handle_info(:tick, state) do
    run()
    Process.send_after(self(), :tick, @poll_ms)
    {:noreply, %{state | last_run: System.system_time(:second)}}
  end

  @script_rel "tools/librechat_seed/globalize.py"

  @doc """
  Absolute path to the repo-root `globalize.py`, or `nil` when it cannot be found.

  Searched upward from `File.cwd!/0` (dev: `active_inference/`, release: `/app`)
  and from this module's source directory, plus `WORKSHOP_REPO_ROOT` when set.
  (The previous code joined a *list* of `".."` segments, which yielded a literal
  `workbench_web/........` path, so the watcher silently never ran — #125.)
  """
  @spec script_path() :: Path.t() | nil
  def script_path do
    env = System.get_env("WORKSHOP_REPO_ROOT")
    starts = Enum.reject([env, File.cwd!(), Path.dirname(__ENV__.file)], &is_nil/1)

    starts
    |> Enum.flat_map(&ancestors/1)
    |> Enum.map(&Path.join(&1, @script_rel))
    |> Enum.find(&File.exists?/1)
  end

  defp ancestors(dir) do
    dir = Path.expand(dir)
    parent = Path.dirname(dir)
    if parent == dir, do: [dir], else: [dir | ancestors(parent)]
  end

  defp run do
    case script_path() do
      nil ->
        Logger.warning(
          "[grants_watcher] #{@script_rel} not found from #{File.cwd!()}; set WORKSHOP_REPO_ROOT"
        )

      script ->
        root = script |> Path.dirname() |> Path.dirname() |> Path.dirname()

        case System.cmd(python_binary(), [script],
               cd: root,
               env: [{"PYTHONIOENCODING", "utf-8"}],
               stderr_to_stdout: true
             ) do
          {out, 0} ->
            Logger.debug("[grants_watcher] ok — #{String.slice(out, -120, 120)}")

          {out, code} ->
            Logger.warning("[grants_watcher] exit #{code}: #{String.slice(out, -200, 200)}")
        end
    end
  rescue
    e ->
      Logger.warning("[grants_watcher] exception: #{inspect(e)}")
  end

  defp python_binary do
    cond do
      find_executable("python3") -> "python3"
      find_executable("python") -> "python"
      true -> "python"
    end
  end

  defp find_executable(bin), do: System.find_executable(bin) != nil
end
