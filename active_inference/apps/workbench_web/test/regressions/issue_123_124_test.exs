defmodule WorkbenchWeb.Regressions.Issue123Test do
  @moduledoc """
  #123 the apps page re-read every module's docs per visit; a half-written
       `agents.json` raised on every lookup.
  #124 a malformed action packet raised FunctionClauseError.
  """
  use ExUnit.Case, async: false

  alias WorkbenchWeb.Docs.ApiCatalog
  alias WorkbenchWeb.LibreChatAgents

  @moduletag issue: [123, 124]

  test "#123 the apps summary is computed once per build and matches the catalogue" do
    first = ApiCatalog.summary()

    for {{app, rows}, {app2, modules}} <- Enum.zip(first, ApiCatalog.all()) do
      assert app == app2

      assert Enum.map(rows, &{&1.module, &1.functions}) ==
               Enum.map(modules, &{&1.module, length(&1.functions)})
    end

    assert :erts_debug.same(ApiCatalog.summary(), ApiCatalog.summary())
  end

  @tag :tmp_dir
  test "#123 agents.json: re-read on change, last good map on a truncated file", %{tmp_dir: dir} do
    path = Path.join(dir, "agents.json")
    Application.put_env(:workbench_web, :librechat_agents_path, path)
    on_exit(fn -> Application.delete_env(:workbench_web, :librechat_agents_path) end)

    assert LibreChatAgents.get("a") == nil
    File.write!(path, ~s({"a": "agent_1"}))
    assert LibreChatAgents.get("a") == "agent_1"
    File.write!(path, ~s({"a": "agent_22", "b"))
    assert LibreChatAgents.get("a") == "agent_1"
    File.write!(path, ~s({"a": "agent_333"}))
    assert LibreChatAgents.get("a") == "agent_333"
  end

  test "#124 a malformed action packet is an ArgumentError" do
    for bad <- [%{"t" => 0}, %{t: 0, action: :move_east, agent_id: "a"}, nil] do
      assert_raise ArgumentError, fn -> SharedContracts.ActionPacket.new(bad) end
    end
  end
end
