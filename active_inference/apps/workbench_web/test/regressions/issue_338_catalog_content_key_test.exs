defmodule WorkbenchWeb.Regressions.Issue338CatalogContentKeyTest do
  @moduledoc """
  #338 -- the catalog cache key used the beam's whole-second mtime and size, so a
  recompile within the same second that kept the size served stale docs forever.
  The key now covers the beam's content.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [338]

  alias WorkbenchWeb.Docs.ApiCatalog

  test "a same-size, same-mtime change of a module's beam invalidates the cache" do
    Application.put_env(:workbench_web, :api_catalog_recheck_ms, 0)
    on_exit(fn -> Application.delete_env(:workbench_web, :api_catalog_recheck_ms) end)

    # A module that the catalog never renders (hidden), so changing a byte of its
    # already-loaded beam cannot affect the documentation itself.
    beam = :code.which(WorkbenchWeb.Application) |> to_string()
    original = File.read!(beam)
    mtime = File.stat!(beam, time: :posix).mtime

    on_exit(fn ->
      File.write!(beam, original)
      File.touch!(beam, mtime)
    end)

    _ = ApiCatalog.all()
    {key_before, _, _} = :persistent_term.get({ApiCatalog, :all})

    size = byte_size(original) - 1
    <<head::binary-size(^size), last>> = original
    File.write!(beam, <<head::binary, Bitwise.bxor(last, 1)>>)
    File.touch!(beam, mtime)

    assert File.stat!(beam, time: :posix).mtime == mtime
    assert File.stat!(beam).size == byte_size(original)

    builds = ApiCatalog.build_count()
    _ = ApiCatalog.all()
    {key_after, _, _} = :persistent_term.get({ApiCatalog, :all})

    assert key_after != key_before
    assert ApiCatalog.build_count() == builds + 1
  end
end
