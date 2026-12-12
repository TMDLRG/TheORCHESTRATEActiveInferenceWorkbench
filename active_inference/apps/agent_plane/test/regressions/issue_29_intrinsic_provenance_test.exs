defmodule AgentPlane.Regressions.Issue29IntrinsicProvenanceTest do
  @moduledoc """
  #29 item 11 — equation provenance was ambient: an unwrapped `choose_action` for
  bundle B nested inside agent A's `with_agent_context` emitted every span tagged
  `agent_id: "agent-A"`. Bundle-bearing DiscreteTime calls now carry their own
  provenance (bundle/spec/family); an ambient context whose bundle differs is not
  applied, and the spans are attributed to the call's own bundle with no agent.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [29]
  @moduletag :capture_log

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.BundleBuilder
  alias AgentPlane.Telemetry.{Bus, Context}
  alias SharedContracts.Blanket
  alias WorldModels.EventLog
  alias WorldModels.EventLog.Writer

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    start_supervised!(Writer)
    _ = Bus.attach()
    :ok
  end

  defp bundle(spec_id) do
    BundleBuilder.for_maze(
      width: 3,
      height: 3,
      start_idx: 0,
      goal_idx: 8,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 2,
      policy_depth: 2,
      spec_id: spec_id
    )
  end

  defp eq_events do
    :ok = Writer.flush()
    EventLog.query(type: "equation.evaluated")
  end

  test "a call for bundle B inside agent A's scope is not attributed to agent A" do
    a = bundle("spec-A")
    b = bundle("spec-B")

    ctx_a = %{agent_id: "agent-A", spec_id: "spec-A", bundle_id: a.bundle_id}

    Context.with_agent_context(ctx_a, fn ->
      DT.choose_action(b, DT.fresh_beliefs(b), [], 0)
    end)

    events = eq_events()
    assert events != []
    refute Enum.any?(events, &(&1.provenance.agent_id == "agent-A"))
    assert Enum.all?(events, &(&1.provenance.bundle_id == b.bundle_id))
    assert Enum.all?(events, &(&1.provenance.spec_id == "spec-B"))
    assert Enum.all?(events, &is_binary(&1.provenance.equation_id))
  end

  test "a call for the scope's own bundle keeps the agent attribution" do
    a = bundle("spec-A2")
    ctx = %{agent_id: "agent-A2", spec_id: "spec-A2", bundle_id: a.bundle_id}

    Context.with_agent_context(ctx, fn ->
      DT.choose_action(a, DT.fresh_beliefs(a), [], 0)
    end)

    events = eq_events()
    assert events != []
    assert Enum.all?(events, &(&1.provenance.agent_id == "agent-A2"))
  end
end
