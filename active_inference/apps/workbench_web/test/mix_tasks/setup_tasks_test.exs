defmodule WorkbenchWeb.SetupTasksTest do
  @moduledoc """
  Fresh-clone setup tasks (#47): the labs source path must resolve to the repo
  root, and the audio/book tasks must be no-ops (not failures) when only the
  committed artifacts exist.
  """
  use ExUnit.Case, async: false

  alias Mix.Tasks.WorkbenchWeb.{ChunkBook, SyncAudio, SyncLabs}

  @repo_root Path.expand("../../../../../", __DIR__)

  test "sync_labs source_dir is the repo-root learninglabs directory" do
    assert SyncLabs.source_dir() == Path.join(@repo_root, "learninglabs")
    assert File.dir?(SyncLabs.source_dir())
    # Every lab the repo ships is copied (the claim "seven labs" was stale).
    html = Path.wildcard(Path.join(SyncLabs.source_dir(), "*.html"))
    assert length(html) >= 15
    assert Enum.any?(html, &String.contains?(&1, "cbt_module_01"))
  end

  test "sync_audio and chunk_book succeed on a clone without the gitignored sources" do
    refute File.dir?(Path.join(@repo_root, "audio book"))

    cwd = File.cwd!()
    tmp = Path.join(System.tmp_dir!(), "no_sources_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    try do
      File.cd!(tmp)
      Mix.shell(Mix.Shell.Process)
      assert :ok = catch_ok(fn -> SyncAudio.run([]) end)
      assert :ok = catch_ok(fn -> ChunkBook.run([]) end)
    after
      File.cd!(cwd)
      Mix.shell(Mix.Shell.IO)
      File.rm_rf!(tmp)
    end
  end

  # The tasks signal failure with `exit({:shutdown, 1})`; success returns.
  defp catch_ok(fun) do
    fun.()
    :ok
  catch
    :exit, reason -> {:exit, reason}
  end
end
