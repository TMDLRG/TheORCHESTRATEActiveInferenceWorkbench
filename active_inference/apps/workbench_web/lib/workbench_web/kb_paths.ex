defmodule WorkbenchWeb.KbPaths do
  @moduledoc """
  Resolves the on-disk paths to the curated Jido knowledgebase and the
  upstream Jido guides, which live **outside** the umbrella (at the repo
  root, alongside `active_inference/`).

  Centralised here so the guide LiveViews don't each re-invent the walk.

  Resolution is lazy and runtime: we probe a small set of candidate
  locations relative to `File.cwd!/0` and `__DIR__`.  The first one
  whose `MASTER-INDEX.md` (for knowledgebase) or directory (for upstream
  guides) actually exists wins.
  """

  @doc """
  Checks that the knowledgebase index and the upstream guides are on disk.

  Returns `:ok` or `{:error, [missing_description]}`. A release image that
  lacks them serves a dead `/guide/jido` (#138), so `assert_available!/0`
  calls this at boot.
  """
  @spec check() :: :ok | {:error, [String.t()]}
  def check do
    missing =
      [
        {"knowledgebase/jido/MASTER-INDEX.md", Path.join(knowledgebase_dir(), "MASTER-INDEX.md"),
         :file},
        {"jido/guides/", jido_guides_dir(), :dir}
      ]
      |> Enum.reject(fn
        {_label, path, :file} -> File.regular?(path)
        {_label, path, :dir} -> File.dir?(path)
      end)
      |> Enum.map(fn {label, path, _} -> "#{label} (looked at #{path})" end)

    if missing == [], do: :ok, else: {:error, missing}
  end

  @doc """
  Boot-time guard: logs an error when `check/0` fails and raises when
  `WORKBENCH_STRICT_KB=true` (set in the Docker image, where the files are
  copied in at build time).
  """
  @spec assert_available!() :: :ok
  def assert_available! do
    case check() do
      :ok ->
        :ok

      {:error, missing} ->
        msg =
          "Jido knowledgebase/guides missing, /guide/jido will be empty: " <>
            Enum.join(missing, "; ")

        if System.get_env("WORKBENCH_STRICT_KB") in ["true", "1"] do
          raise msg
        else
          require Logger
          Logger.error(msg)
          :ok
        end
    end
  end

  @doc "Absolute path to `knowledgebase/jido/`, or a non-existent fallback."
  @spec knowledgebase_dir() :: Path.t()
  def knowledgebase_dir do
    candidates()
    |> Enum.map(&Path.join(&1, "knowledgebase/jido"))
    |> Enum.find(&File.dir?/1)
    |> Kernel.||(Path.expand("../knowledgebase/jido", File.cwd!()))
  end

  @doc "Absolute path to `jido/guides/`, or a non-existent fallback."
  @spec jido_guides_dir() :: Path.t()
  def jido_guides_dir do
    candidates()
    |> Enum.map(&Path.join(&1, "jido/guides"))
    |> Enum.find(&File.dir?/1)
    |> Kernel.||(Path.expand("../jido/guides", File.cwd!()))
  end

  # Candidate repo roots.  `mix phx.server` from the umbrella leaves cwd
  # at `active_inference/`, so `../` is the repo root.  `mix phx.server`
  # from the umbrella app leaves cwd at `active_inference/apps/workbench_web/`.
  defp candidates do
    cwd = File.cwd!()

    [
      Path.expand("..", cwd),
      Path.expand("../..", cwd),
      Path.expand("../../..", cwd),
      Path.expand("../../../..", cwd),
      cwd
    ]
    |> Enum.uniq()
  end

  @doc """
  Point the knowledgebase's links to its own files (`06-runtime.md`) at the
  in-app pages. A browser resolves a bare file name against the page URL, which
  gives a path that no route serves. Other links are left as they are.
  """
  @spec link_topics(String.t()) :: String.t()
  def link_topics(markdown) do
    Regex.replace(
      ~r/\]\((?:\.\/)?([A-Za-z0-9][A-Za-z0-9_-]*)\.md(#[^)\s]*)?\)/,
      markdown,
      fn
        _, "MASTER-INDEX", anchor -> "](/guide/jido#{anchor})"
        _, topic, anchor -> "](/guide/jido/#{topic}#{anchor})"
      end
    )
  end

  @doc """
  Resolve a user-supplied knowledgebase topic to a `.md` file path that is
  guaranteed to sit inside `knowledgebase_dir/0` (issue #20).

  Returns `{:ok, path}` or `:error` for anything that is not a plain file
  name (`../`, separators, NUL, leading dot, empty, over-long).
  """
  @spec safe_md_path(term()) :: {:ok, Path.t()} | :error
  def safe_md_path(slug), do: safe_md_path(slug, knowledgebase_dir())

  @windows_devices ~w(con prn aux nul com1 com2 com3 com4 com5 com6 com7 com8 com9
                      lpt1 lpt2 lpt3 lpt4 lpt5 lpt6 lpt7 lpt8 lpt9)

  @doc """
  Like `safe_md_path/1` against an explicit `root` directory.

  Besides the lexical checks, the file itself must not be a symlink (issue
  #100: a link inside the knowledgebase could otherwise point anywhere and
  `File.read` would follow it) and the name must not be a Windows device name
  (`CON`, `NUL`, ...). `Path.expand/1` always uses `/`, so the prefix check is
  the same on Windows and POSIX.
  """
  @spec safe_md_path(term(), Path.t()) :: {:ok, Path.t()} | :error
  def safe_md_path(slug, root) when is_binary(slug) do
    root = Path.expand(root)

    with true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._-]{0,100}\z/, slug),
         false <- String.contains?(slug, ".."),
         false <- device_name?(slug),
         path = Path.expand(Path.join(root, slug <> ".md")),
         true <- String.starts_with?(path, root <> "/"),
         false <- symlink?(path) do
      {:ok, path}
    else
      _ -> :error
    end
  end

  def safe_md_path(_, _), do: :error

  defp device_name?(slug) do
    slug
    |> String.split(".", parts: 2)
    |> hd()
    |> String.downcase()
    |> then(&(&1 in @windows_devices))
  end

  defp symlink?(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :symlink}} -> true
      _ -> false
    end
  end
end
