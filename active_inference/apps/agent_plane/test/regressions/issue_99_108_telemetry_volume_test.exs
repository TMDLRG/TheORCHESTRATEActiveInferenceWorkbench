defmodule AgentPlane.Regressions.Issue99And108TelemetryVolumeTest do
  @moduledoc """
  #99 / #29-9 — the telemetry bus emitted one full `equation.evaluated` event per
  DiscreteTime span, i.e. O(#policies) Mnesia rows per planning tick. It now
  aggregates per (function, arity) per instrumented scope; every event still
  carries an `equation_id`, and the span count is preserved in `data.count`.

  #108 — the agent state accumulated a full telemetry entry per tick forever.
  It is now a bounded ring.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [99, 108, 29]
  @moduletag :capture_log

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.{Act, Perceive, Plan}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Telemetry.{Bus, Context}
  alias SharedContracts.Blanket
  alias WorldModels.EventLog
  alias WorldModels.EventLog.Writer

  @dt_stop [:active_inference_core, :discrete_time, :call, :stop]

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    start_supervised!(Writer)
    _ = Bus.attach()
    on_exit(fn -> Application.delete_env(:agent_plane, :equation_telemetry) end)
    :ok
  end

  defp maze_bundle do
    BundleBuilder.for_maze(
      width: 3,
      height: 3,
      start_idx: 0,
      goal_idx: 8,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 3,
      policy_depth: 3
    )
  end

  # Run one planning call inside an agent context and count the raw spans.
  defp plan_once(agent_id, ctx_extra \\ %{}) do
    bundle = maze_bundle()
    me = self()
    handler = "span-counter-#{System.unique_integer([:positive])}"

    :telemetry.attach(handler, @dt_stop, fn _, _, _, _ -> send(me, :span) end, nil)

    try do
      Context.with_agent_context(Map.merge(%{agent_id: agent_id}, ctx_extra), fn ->
        DT.choose_action(bundle, DT.fresh_beliefs(bundle), [], 0)
      end)
    after
      :telemetry.detach(handler)
    end

    spans = drain(0)
    :ok = Writer.flush()
    {spans, EventLog.query(agent_id: agent_id, type: "equation.evaluated")}
  end

  defp drain(n) do
    receive do
      :span -> drain(n + 1)
    after
      0 -> n
    end
  end

  test "a planning tick emits O(#equations) events, not O(#policies), and loses no provenance" do
    {spans, events} = plan_once("agent-99")

    assert spans > 100, "expected a policy-enumerating tick, got #{spans} spans"
    assert length(events) <= 12, "#{length(events)} events for #{spans} spans"

    # every event still resolves to a registered equation + carries the agent
    assert Enum.all?(events, &is_binary(&1.provenance.equation_id))
    assert Enum.all?(events, &(&1.provenance.agent_id == "agent-99"))

    # nothing is dropped: aggregated counts add back up to the raw span count
    assert events |> Enum.map(& &1.data.count) |> Enum.sum() == spans
  end

  test "mode :full emits individual spans up to a cap, aggregates the rest" do
    Application.put_env(:agent_plane, :equation_telemetry,
      mode: :full,
      max_full_spans_per_scope: 7
    )

    {spans, events} = plan_once("agent-99-full")

    individual = Enum.filter(events, &(&1.data.count == 1 and not Map.get(&1.data, :aggregated)))
    assert length(individual) == 7
    assert length(events) <= 7 + 12
    assert events |> Enum.map(& &1.data.count) |> Enum.sum() == spans
  end

  test "mode :off emits no equation events" do
    Application.put_env(:agent_plane, :equation_telemetry, mode: :off)
    {_spans, events} = plan_once("agent-99-off")
    assert events == []
  end

  test "nested scopes flush their own aggregates under their own agent" do
    bundle = maze_bundle()

    Context.with_agent_context(%{agent_id: "outer-99"}, fn ->
      Context.with_agent_context(%{agent_id: "inner-99"}, fn ->
        DT.choose_action(bundle, DT.fresh_beliefs(bundle), [], 0)
      end)
    end)

    :ok = Writer.flush()
    assert EventLog.query(agent_id: "inner-99", type: "equation.evaluated") != []
    assert EventLog.query(agent_id: "outer-99", type: "equation.evaluated") == []
  end

  test "#108: the agent's telemetry list is a bounded ring" do
    Application.put_env(:agent_plane, :agent_telemetry_ring, 3)
    on_exit(fn -> Application.delete_env(:agent_plane, :agent_telemetry_ring) end)

    final =
      Enum.reduce(1..12, tiny_agent(), fn _, agent ->
        {agent, _dirs} =
          ActiveInferenceAgent.cmd(agent, [
            {Perceive, %{observation: %{obs: [1.0, 0.0]}}},
            Plan,
            Act
          ])

        agent
      end)

    assert final.state.t == 11
    assert length(final.state.telemetry) == 3
    # most recent first
    assert hd(final.state.telemetry).t == 11
  end

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp tiny_agent do
    b = %{
      a: [[0.9, 0.1], [0.1, 0.9]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]], swap: [[0.0, 1.0], [1.0, 0.0]]},
      c: [:math.log(0.9), :math.log(0.1)],
      d: [0.5, 0.5],
      e: nil,
      actions: [:stay, :swap],
      policies: [[:stay], [:swap]],
      horizon: 1,
      obs_adapter: Adapter,
      action_selection: :argmax,
      dims: %{n_states: 2, n_obs: 2},
      spec_id: nil,
      bundle_id: "b",
      family_id: "f",
      primary_equation_ids: [],
      verification_status: :verified_against_source
    }

    ActiveInferenceAgent.new(
      state: %{
        agent_id: "ring-108",
        bundle: b,
        blanket: Blanket.meadow_default(),
        beliefs: DT.fresh_beliefs(b),
        marginal_state_belief: b.d
      }
    )
  end
end
