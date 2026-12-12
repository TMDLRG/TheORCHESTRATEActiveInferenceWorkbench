defmodule WorkbenchWeb.LiveRoutesSmokeTest do
  @moduledoc """
  Every LiveView route mounts (static + connected) under LiveView 1.x, and no
  deprecation or template warning is emitted while doing so (#104).
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog

  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  # Route params that need a real value.
  defp fill("/equations/:id"), do: "/equations/" <> hd(ActiveInferenceCore.Equations.all()).id

  defp fill("/cookbook/:slug"),
    do: "/cookbook/" <> (WorkbenchWeb.Cookbook.Loader.list() |> hd() |> Map.fetch!("slug"))

  defp fill("/learn/chapter/:num"), do: "/learn/chapter/1"

  defp fill("/learn/session/:num/:slug") do
    s =
      WorkbenchWeb.Book.Sessions.all() |> Enum.find(&(&1.chapter == 1)) ||
        hd(WorkbenchWeb.Book.Sessions.all())

    "/learn/session/#{s.chapter}/#{s.slug}"
  end

  defp fill("/guide/examples/:slug"),
    do: "/guide/examples/" <> hd(WorkbenchWeb.GuideLive.ExampleCatalog.all()).slug

  defp fill("/guide/technical/api/:module"),
    do: "/guide/technical/api/Elixir.ActiveInferenceCore.DiscreteTime"

  defp fill(path), do: if(String.contains?(path, ":"), do: nil, else: path)

  defp paths do
    WorkbenchWeb.Router.__routes__()
    |> Enum.filter(&match?(%{metadata: %{phoenix_live_view: _}}, &1))
    |> Enum.map(& &1.path)
    |> Enum.uniq()
    |> Enum.map(&fill/1)
    |> Enum.reject(&is_nil/1)
  end

  test "every parameter-free / fillable LiveView route renders without warnings" do
    paths = paths()
    assert length(paths) > 30, "route list unexpectedly small: #{inspect(paths)}"

    log =
      capture_log([level: :warning], fn ->
        for path <- paths do
          conn =
            build_conn()
            |> Plug.Test.init_test_session(%{"owner_id" => "owner-smoke-0123456789abcdef"})

          case live(conn, path) do
            {:ok, _view, html} -> assert is_binary(html), path
            {:error, {kind, _}} when kind in [:redirect, :live_redirect] -> :ok
            other -> flunk("#{path} -> #{inspect(other)}")
          end
        end
      end)

    refute log =~ ~r/deprecat/i, log
    refute log =~ ~r/(undefined function|template).*warning/i, log
  end
end
