defmodule WorkbenchWeb.Regressions.Issue123CatalogCachesTest do
  @moduledoc """
  #123 — `/guide/technical/apps` re-introspected every umbrella module on each
  mount, and `LibreChatAgents` re-read + `Jason.decode!`d its JSON per lookup (a
  half-written file raised `Jason.DecodeError` -> 500).
  """
  use ExUnit.Case, async: false

  @moduletag issue: [123]

  alias WorkbenchWeb.Docs.ApiCatalog
  alias WorkbenchWeb.LibreChatAgents

  test "ApiCatalog.all/0 is cached: the second call (beam-stamp check only) is much cheaper than the first" do
    :persistent_term.erase({ApiCatalog, :all})

    {cold, first} = :timer.tc(fn -> ApiCatalog.all() end)
    {warm, second} = :timer.tc(fn -> ApiCatalog.all() end)

    assert first == second
    assert warm * 10 < cold, "warm #{warm}us vs cold #{cold}us"
  end

  describe "LibreChatAgents" do
    setup do
      path = Path.join([Application.app_dir(:workbench_web, "priv"), "librechat", "agents.json"])
      original = File.read(path)

      on_exit(fn ->
        case original do
          {:ok, body} -> File.write!(path, body)
          _ -> File.rm(path)
        end

        :persistent_term.erase({LibreChatAgents, :cache})
      end)

      {:ok, path: path}
    end

    test "a truncated agents.json yields an empty map instead of raising", %{path: path} do
      File.write!(path, ~s({"aif-tutor-real": "agent_1", "aif-tut))
      :persistent_term.erase({LibreChatAgents, :cache})

      assert LibreChatAgents.all() == %{}
      assert LibreChatAgents.get("aif-tutor-real") == nil
    end

    test "the decoded map is cached but a changed file is picked up", %{path: path} do
      File.write!(path, ~s({"a": "1"}))
      :persistent_term.erase({LibreChatAgents, :cache})
      assert LibreChatAgents.get("a") == "1"

      # larger content => different {mtime, size} stamp even within one second
      File.write!(path, ~s({"a": "2", "b": "3333"}))
      assert LibreChatAgents.get("a") == "2"
      assert LibreChatAgents.get("b") == "3333"
    end
  end
end
