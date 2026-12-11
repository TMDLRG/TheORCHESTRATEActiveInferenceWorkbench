defmodule WorkbenchWeb.Regressions.Issue20And21Test do
  @moduledoc """
  #20 path traversal in /guide/jido/:topic; #21 atom-table exhaustion via
  request-supplied strings (/api/uber-help).
  """
  use WorkbenchWeb.ConnCase, async: true

  alias WorkbenchWeb.{KbPaths, SafeAtom}
  alias WorkbenchWeb.Qwen.{PageContext, SystemPrompt}

  @moduletag issue: [20, 21]

  describe "#20 KbPaths.safe_md_path/1" do
    test "accepts plain topic names inside the knowledgebase" do
      assert {:ok, path} = KbPaths.safe_md_path("00-philosophy")
      assert String.starts_with?(path, Path.expand(KbPaths.knowledgebase_dir()) <> "/")
    end

    test "rejects traversal, separators, dotfiles, NUL and non-strings" do
      for bad <- [
            "../secret",
            "../../../etc/passwd",
            "a/b",
            "a\\b",
            "..",
            ".hidden",
            "",
            "x\0y",
            String.duplicate("a", 500),
            nil,
            :atom
          ] do
        assert :error = KbPaths.safe_md_path(bad), "should reject #{inspect(bad)}"
      end
    end
  end

  describe "#20 GET /guide/jido/:topic" do
    setup do
      marker = Path.join(Path.dirname(KbPaths.knowledgebase_dir()), "issue20_marker.md")
      File.write!(marker, "ISSUE20-TRAVERSAL-MARKER")
      on_exit(fn -> File.rm(marker) end)
      :ok
    end

    test "an encoded ../ topic cannot read files outside knowledgebase/jido", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/guide/jido/..%2Fissue20_marker")
      refute html =~ "ISSUE20-TRAVERSAL-MARKER"
    end
  end

  describe "#21 POST /api/uber-help hardening" do
    test "non-JSON (cross-site form) posts are refused", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post("/api/uber-help", "user_msg=hi")

      assert conn.status == 415
    end

    test "oversized messages are refused", %{conn: conn} do
      conn =
        conn
        |> Plug.Test.init_test_session(%{"owner_id" => "owner-0123456789abcdef"})
        |> put_req_header("content-type", "application/json")
        |> post("/api/uber-help", Jason.encode!(%{user_msg: String.duplicate("a", 20_000)}))

      assert conn.status == 413
    end
  end
end

defmodule WorkbenchWeb.Regressions.Issue21AtomTableTest do
  # async: false -- :erlang.system_info(:atom_count) is VM-global, so this
  # must not run alongside tests that load code / create atoms.
  use ExUnit.Case, async: false

  alias WorkbenchWeb.SafeAtom
  alias WorkbenchWeb.Qwen.{PageContext, SystemPrompt}

  @moduletag issue: [21]

  describe "#21 request data never creates atoms" do
    # The VM-wide atom count is noisy (background processes create atoms), so
    # assert the property directly: no atom exists for any string we sent.
    defp atom_exists?(s) do
      _ = String.to_existing_atom(s)
      true
    rescue
      ArgumentError -> false
    end

    test "unique page_type/page_key/path values never become atoms" do
      # Warm up so lazily loaded code paths run once.
      for t <- ["guide", "session", "nope"] do
        _ = SystemPrompt.render(PageContext.build(%{"page_type" => t, "page_key" => "x"}))
      end

      tag = "i21#{System.unique_integer([:positive])}"

      for i <- 1..3000 do
        params = %{
          "user_msg" => "hi",
          "page_type" => "#{tag}_type_#{i}",
          "page_key" => "#{tag}-key-#{i}",
          "path" => "#{tag}_path_#{i}"
        }

        _ = SystemPrompt.render(PageContext.build(params))
        _ = SystemPrompt.render(PageContext.build(Map.put(params, "page_type", "guide")))
      end

      leaked =
        for i <- 1..3000,
            s <- ["#{tag}_type_#{i}", "#{tag}_key_#{i}", "#{tag}-key-#{i}", "#{tag}_path_#{i}"],
            atom_exists?(s),
            do: s

      assert leaked == [], "request strings became atoms, e.g. #{inspect(Enum.take(leaked, 3))}"
    end

    test "SafeAtom never creates atoms and falls back safely" do
      s = "issue21_definitely_not_an_atom_#{System.unique_integer([:positive])}"
      assert SafeAtom.existing(s) == nil
      refute atom_exists?(s)
      assert SafeAtom.path("nope") == :real
      assert SafeAtom.path("kid") == :kid
    end
  end
end
