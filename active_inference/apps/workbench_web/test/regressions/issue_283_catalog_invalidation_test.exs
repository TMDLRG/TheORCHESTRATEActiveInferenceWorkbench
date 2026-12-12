defmodule WorkbenchWeb.Regressions.Issue283CatalogInvalidationTest do
  @moduledoc """
  #283 -- `ApiCatalog` was keyed on the module-name set only (a recompile never
  invalidated it) and had no single-flight (concurrent cold callers each ran the
  whole introspection); `LibreChatAgents` used a second-resolution mtime stamp.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [283]

  alias WorkbenchWeb.Docs.ApiCatalog
  alias WorkbenchWeb.LibreChatAgents

  test "concurrent cold callers share one build (single flight)" do
    :persistent_term.erase({ApiCatalog, :all})
    before = ApiCatalog.build_count()

    results =
      1..6
      |> Enum.map(fn _ -> Task.async(fn -> ApiCatalog.all() end) end)
      |> Task.await_many(60_000)

    assert ApiCatalog.build_count() - before == 1
    assert results |> Enum.uniq() |> length() == 1
  end

  test "recompiling a module (its .beam changes) invalidates the cached catalog" do
    Application.put_env(:workbench_web, :api_catalog_recheck_ms, 0)
    on_exit(fn -> Application.delete_env(:workbench_web, :api_catalog_recheck_ms) end)
    _ = ApiCatalog.all()
    {key_before, _, _} = :persistent_term.get({ApiCatalog, :all})

    beam = :code.which(ApiCatalog) |> to_string()
    original = File.stat!(beam, time: :posix).mtime
    File.touch!(beam, original + 3_600)
    on_exit(fn -> File.touch!(beam, original) end)

    builds = ApiCatalog.build_count()
    _ = ApiCatalog.all()
    {key_after, _, _} = :persistent_term.get({ApiCatalog, :all})

    assert key_after != key_before
    assert ApiCatalog.build_count() == builds + 1
  end

  test "LibreChatAgents sees a same-size rewrite within the same second" do
    path = Path.join([Application.app_dir(:workbench_web, "priv"), "librechat", "agents.json"])
    original = File.read(path)

    on_exit(fn ->
      case original do
        {:ok, body} -> File.write!(path, body)
        _ -> File.rm(path)
      end
    end)

    File.write!(path, ~s({"a": "1111"}))
    assert LibreChatAgents.get("a") == "1111"
    File.write!(path, ~s({"a": "2222"}))
    assert LibreChatAgents.get("a") == "2222"
  end
end
