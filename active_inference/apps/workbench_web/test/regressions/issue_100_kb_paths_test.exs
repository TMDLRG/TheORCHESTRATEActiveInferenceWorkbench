defmodule WorkbenchWeb.Regressions.Issue100KbPathsTest do
  @moduledoc "#100: KbPaths followed symlinks out of the knowledgebase and accepted device names."
  use ExUnit.Case, async: true

  alias WorkbenchWeb.KbPaths

  @moduletag issue: [100]

  setup do
    root = Path.join(System.tmp_dir!(), "kb-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    File.write!(Path.join(root, "01-agents.md"), "# ok")
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root}
  end

  test "plain files resolve; traversal and device names do not", %{root: root} do
    assert {:ok, path} = KbPaths.safe_md_path("01-agents", root)
    assert File.read!(path) == "# ok"

    for bad <- ["../etc", "a/b", "", ".hidden", "CON", "nul", "COM1.x", "lpt9"] do
      assert KbPaths.safe_md_path(bad, root) == :error, bad
    end
  end

  test "a symlink inside the knowledgebase is refused", %{root: root} do
    outside = Path.join(System.tmp_dir!(), "secret-#{System.unique_integer([:positive])}.md")
    File.write!(outside, "secret")
    on_exit(fn -> File.rm(outside) end)

    case File.ln_s(outside, Path.join(root, "leak.md")) do
      :ok -> assert KbPaths.safe_md_path("leak", root) == :error
      {:error, _} -> :ok
    end
  end
end
