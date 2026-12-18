defmodule WorkbenchWeb.GuideLive.TechnicalTest do
  @moduledoc """
  Smoke tests for the in-app technical reference routes added by the
  documentation pass. Every `/guide/technical/*` route must render
  without crashing.
  """
  use WorkbenchWeb.ConnCase, async: true

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WorkbenchWeb.Endpoint

  describe "/guide/technical" do
    test "index renders with links to every subsection" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical")
      assert html =~ "Technical reference"
      assert html =~ "Architecture"
      assert html =~ "Apps"
      assert html =~ "Signals"
      assert html =~ "Data"
      assert html =~ "Configuration"
      assert html =~ "Verification"
    end

    test "architecture page renders" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/architecture")
      assert html =~ "plane"
      assert html =~ "SHARED CONTRACTS"
      assert html =~ "Markov blanket"
    end

    test "apps page lists all seven umbrella apps" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/apps")

      for app <-
            ~w(active_inference_core shared_contracts world_plane agent_plane world_models composition_runtime workbench_web) do
        assert html =~ app, "apps page should mention #{app}"

        # The heading is rendered unconditionally; an empty/unloaded catalog shows
        # "0 public modules loaded" (issue #140), so require a positive count.
        assert [_, count] =
                 Regex.run(~r/<h2>#{app}<\/h2>\s*<p[^>]*>\s*(\d+) public modules/s, html),
               "apps page has no module count for #{app}"

        assert String.to_integer(count) > 0, "#{app} lists 0 modules"
      end
    end

    test "signals page lists at least one event per kind" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/signals")
      assert html =~ "Telemetry events"
      assert html =~ "WorldModels event log"
      assert html =~ "Jido signals"
      assert html =~ "Jido directives"
      assert html =~ "equation.evaluated"
      assert html =~ "active_inference.action"
    end

    test "data page renders the Mnesia tables section" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/data")
      assert html =~ ":world_models_events"
      assert html =~ ":world_models_specs"
      assert html =~ ":world_models_live_agents"
    end

    test "config page lists known env keys" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/config")
      assert html =~ ":mnesia, :dir"
      assert html =~ ":world_models, :auto_start_event_log"
      assert html =~ "AgentPlane.JidoInstance"
    end

    test "verification page shows manifest and rollup" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/verification")
      assert html =~ "Verified"
      assert html =~ "Scaffolded"
    end

    # The equation row of the rollup counted :verified, :scaffolded and :uncertain,
    # statuses no registry record has, so it always read 0 / 0 / 0.
    test "verification rollup counts the registry's own statuses, as the registry has them" do
      alias ActiveInferenceCore.{Equation, Equations}

      {:ok, view, _html} = live(build_conn(), "/guide/technical/verification")
      records = Equations.all()
      expected = Enum.frequencies_by(records, & &1.verification_status)

      # Every status a record carries is a documented one, and statuses/0 is the
      # whole `verification` type, so each record is counted on a documented row.
      documented = Keyword.keys(Equation.statuses())
      assert Map.keys(expected) -- documented == []

      {:ok, types} = Code.Typespec.fetch_types(Equation)

      [{:type, _, :union, members}] =
        for {:type, {:verification, union, []}} <- types, do: union

      assert Enum.sort(for({:atom, _, a} <- members, do: a)) == Enum.sort(documented)

      shown =
        for {status, meaning} <- Equation.statuses(), into: %{} do
          row = view |> element("#equation-status-#{status}") |> render()
          # Labelled as on /equations, with the documented meaning.
          assert row =~ render_component(&WorkbenchWeb.CoreComponents.tag/1, value: status)
          assert row =~ meaning |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
          [_, n] = Regex.run(~r/<td class="count">\s*(\d+)\s*<\/td>/, row)
          {status, String.to_integer(n)}
        end

      assert shown == Map.new(documented, &{&1, Map.get(expected, &1, 0)})
      assert Enum.sum(Map.values(shown)) == length(records)
      # Not all zero: the registry has verified records and one corrected erratum (B.47).
      assert shown.verified_against_source + shown.verified_against_source_and_appendix > 0
      assert shown.corrected_apparent_erratum == 1

      total = view |> element("#equation-status-total") |> render()
      assert total =~ ~r/<td class="count">\s*#{length(records)}\s*<\/td>/
    end

    test "per-module page renders a known module" do
      {:ok, _view, html} =
        live(build_conn(), "/guide/technical/api/Elixir.ActiveInferenceCore.DiscreteTime")

      # Content only the found-module render has -- the not-found page also
      # echoes the requested module name (issue #140).
      assert html =~ "Module docs"
      assert html =~ "choose_action"
      refute html =~ "Module not found"
    end

    test "per-module page for a nonexistent module is the not-found page" do
      {:ok, _view, html} = live(build_conn(), "/guide/technical/api/Elixir.Fake.DiscreteTime")

      assert html =~ "Module not found"
      refute html =~ "Module docs"
    end

    test "per-module page handles unknown module gracefully" do
      {:ok, _view, html} =
        live(build_conn(), "/guide/technical/api/Elixir.Nonexistent.Module.XYZ")

      assert html =~ "Module not found"
      assert html =~ "not a known umbrella module"
    end
  end

  describe "/guide index links to /guide/technical" do
    test "the existing guide landing has the new link" do
      {:ok, _view, html} = live(build_conn(), "/guide")
      assert html =~ "Technical reference"
      assert html =~ "/guide/technical"
    end
  end
end
