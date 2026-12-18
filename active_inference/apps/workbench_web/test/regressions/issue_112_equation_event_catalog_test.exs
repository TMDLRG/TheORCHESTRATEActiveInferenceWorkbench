defmodule WorkbenchWeb.Regressions.Issue112EquationEventCatalogTest do
  @moduledoc """
  #112 — the event catalog documented payload keys the bus does not emit
  (`fn`, `equation_ids`). The catalogued `equation.evaluated` payload must name
  every key of a real event (and not the removed ones).
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [112]
  @moduletag :capture_log

  alias AgentPlane.Telemetry.{Bus, Context}
  alias WorkbenchWeb.Docs.EventCatalog
  alias WorldModels.EventLog

  test "the catalogued equation.evaluated payload matches the keys actually emitted" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    # The batching writer, as dev and prod run it: its flush/0 answers for this test's
    # events only (issue #72: without a writer it also reports earlier failed writes).
    start_supervised!(WorldModels.EventLog.Writer)
    _ = Bus.attach()

    Context.with_agent_context(%{agent_id: "agent-112"}, fn ->
      :telemetry.execute(
        [:active_inference_core, :discrete_time, :call, :stop],
        %{duration: 5},
        %{fn: :choose_action, arity: 4}
      )
    end)

    :ok = WorldModels.EventLog.Writer.flush()
    [event] = EventLog.query(agent_id: "agent-112", type: "equation.evaluated")
    assert event.provenance.equation_id == "eq_4_14_policy_posterior"

    entry =
      Enum.find(EventCatalog.all(), &(&1.kind == :event_log and &1.name == "equation.evaluated"))

    for key <- Map.keys(event.data) do
      assert entry.payload =~ "#{key}:", "catalog payload does not mention emitted key #{key}"
    end

    refute entry.payload =~ "equation_ids"
    refute entry.payload =~ "%{fn:"
  end
end
