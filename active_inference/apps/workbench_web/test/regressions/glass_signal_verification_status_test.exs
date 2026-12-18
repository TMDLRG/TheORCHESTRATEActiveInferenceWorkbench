defmodule WorkbenchWeb.Regressions.GlassSignalVerificationStatusTest do
  @moduledoc """
  `/glass/signal/:id` showed the driving equation's status in a green
  `tag verified` span whatever the status was, so the corrected apparent
  erratum B.47 looked verified there. The span is now the `tag` component the
  `/equations` pages use: the record's own status, with their label and class.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias ActiveInferenceCore.Equations
  alias WorkbenchWeb.RunOwners
  alias WorldModels.{Event, EventLog, EventLog.Setup}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag :capture_log

  @owner "owner-glass-status-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn, do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => @owner})

  defp signal_for(equation_id) do
    agent_id = "agent-glass-status-#{System.unique_integer([:positive])}"
    :ok = RunOwners.claim_agent(agent_id, @owner)

    event =
      Event.new(%{
        type: "equation.evaluated",
        provenance: %{agent_id: agent_id, spec_id: "spec-#{agent_id}", equation_id: equation_id},
        data: %{t: 0}
      })

    :ok = EventLog.append(event)
    _ = EventLog.Writer.flush()
    event.id
  end

  # The paragraph that carries the status on the signal page.
  defp verification_tag(html) do
    [_, span] = Regex.run(~r/verification:\s*(?:<!--.*?-->\s*)?(<span[^>]*>[^<]*<\/span>)/s, html)
    span
  end

  test "each status is shown as the equations pages show it" do
    # One record per status the registry uses: B.47 is the corrected apparent erratum.
    picks =
      Equations.all()
      |> Enum.group_by(& &1.verification_status)
      |> Enum.map(fn {status, [eq | _]} -> {status, eq} end)

    assert Keyword.has_key?(picks, :corrected_apparent_erratum)
    assert length(picks) >= 3

    for {status, eq} <- picks do
      {:ok, _view, html} = live(conn(), "/glass/signal/#{signal_for(eq.id)}")
      assert html =~ eq.id

      expected = render_component(&WorkbenchWeb.CoreComponents.tag/1, value: status)
      {:ok, _view, show} = live(build_conn(), "/equations/#{eq.id}")
      # The same span as on the equation's own page.
      assert show =~ expected
      assert verification_tag(html) == String.trim(expected)
    end
  end

  test "the corrected apparent erratum is not shown as verified" do
    eq = Equations.fetch("eq_B_47_predictive_coding_hierarchy")
    assert eq.verification_status == :corrected_apparent_erratum

    {:ok, _view, html} = live(conn(), "/glass/signal/#{signal_for(eq.id)}")
    tag = verification_tag(html)

    assert tag =~ "corrected (apparent erratum)"
    refute tag =~ ~s(class="tag verified")
    refute tag =~ "corrected_apparent_erratum"
  end
end
