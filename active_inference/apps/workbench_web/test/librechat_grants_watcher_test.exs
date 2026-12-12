defmodule WorkbenchWeb.LibreChatGrantsWatcherTest do
  use ExUnit.Case, async: true

  test "the watcher resolves the repo's globalize.py (#125)" do
    script = WorkbenchWeb.LibreChatGrantsWatcher.script_path()
    assert is_binary(script)
    assert File.exists?(script)
    assert String.ends_with?(script, "tools/librechat_seed/globalize.py")
  end
end
