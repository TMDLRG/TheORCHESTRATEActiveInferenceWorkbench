defmodule Mix.Tasks.WorkbenchWeb.SyncLabs do
  @moduledoc """
  Copies every standalone learning-lab HTML file from the repo-root
  `learninglabs/` directory into `apps/workbench_web/priv/static/learninglabs/`
  so the Phoenix endpoint can serve them via `Plug.Static`.

  Idempotent — overwrites on every run. Intended to be called:

    * manually during dev (`mix workbench_web.sync_labs`) after editing a lab,
    * at Docker-build time just before `mix release`, and
    * as part of the release assemble step via `:mix_release`.
  """
  @shortdoc "Copy learninglabs/*.html into workbench_web priv/static/learninglabs/"

  use Mix.Task

  @doc """
  Absolute path of the repo-root `learninglabs/` source directory.

  This file lives at `apps/workbench_web/lib/mix/tasks/`, so the repository
  root is six levels up (`tasks → mix → lib → workbench_web → apps →
  active_inference → root`). The same arithmetic gives `/learninglabs` inside
  the Docker builder, where the umbrella is copied to `/build`. (#47: five
  levels resolved to `active_inference/learninglabs`, which does not exist.)
  """
  @spec source_dir() :: Path.t()
  def source_dir, do: Path.expand("../../../../../../learninglabs", __DIR__)

  @impl true
  def run(_args) do
    src = source_dir()
    dest = Path.expand("../../../priv/static/learninglabs", __DIR__)

    unless File.dir?(src) do
      Mix.shell().error("learninglabs source not found at #{src}")
      exit({:shutdown, 1})
    end

    File.mkdir_p!(dest)

    html_files =
      src
      |> Path.join("*.html")
      |> Path.wildcard()

    if html_files == [] do
      Mix.shell().error("no *.html files found in #{src}")
      exit({:shutdown, 1})
    end

    for file <- html_files do
      target = Path.join(dest, Path.basename(file))
      File.cp!(file, target)
    end

    Mix.shell().info("Synced #{length(html_files)} labs → #{Path.relative_to_cwd(dest)}")
  end
end
