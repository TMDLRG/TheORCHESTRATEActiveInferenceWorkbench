defmodule AgentPlane.Regressions.Issue282SpanCountsTest do
  @moduledoc """
  #282 -- spans emitted outside a `with_agent_context` scope (`apply_precision`,
  `marginal_over_policies`, `inference_log_a` ran before/after the wrapped sweep) were
  dropped by the aggregator, so persisted `data.count` undercounted the work. For every
  agent action the persisted counts must add back up to the raw span count.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [282]
  @moduletag :capture_log

  alias AgentPlane.Actions.{GreedyLoudest, Perceive, Plan, SophisticatedPlan}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Telemetry.Bus
  alias SharedContracts.Blanket
  alias WorldModels.EventLog
  alias WorldModels.EventLog.Writer

  @dt_stop [:active_inference_core, :discrete_time, :call, :stop]

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    start_supervised!(Writer)
    _ = Bus.attach()
    :ok
  end

  defp agent(id) do
    blanket = Blanket.maze_default()

    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: blanket,
        horizon: 2,
        policy_depth: 2
      )

    ActiveInferenceAgent.fresh(id, bundle, blanket, goal_idx: 8)
  end

  defp obs do
    world = WorldPlane.Worlds.tiny_open_goal()
    {:ok, e} = WorldPlane.Engine.start_link(maze: world, blanket: Blanket.maze_default())
    WorldPlane.Engine.current_observation(e)
  end

  defp count_spans(fun) do
    me = self()
    h = "c282-#{System.unique_integer([:positive])}"
    :telemetry.attach(h, @dt_stop, fn _, _, m, _ -> send(me, {:span, m.fn}) end, nil)

    try do
      fun.()
    after
      :telemetry.detach(h)
    end

    drain(%{})
  end

  defp drain(acc) do
    receive do
      {:span, fn_name} -> drain(Map.update(acc, fn_name, 1, &(&1 + 1)))
    after
      0 -> acc
    end
  end

  defp persisted(agent_id) do
    :ok = Writer.flush()

    for e <- EventLog.query(agent_id: agent_id, type: "equation.evaluated"), reduce: %{} do
      acc -> Map.update(acc, e.data.fn_name, e.data.count, &(&1 + e.data.count))
    end
  end

  for {name, actions} <- [
        perceive: [:perceive],
        perceive_plan: [:perceive, :plan],
        perceive_sophisticated: [:perceive, :sophisticated],
        perceive_greedy: [:perceive, :greedy]
      ] do
    test "#{name}: persisted counts add back up to the raw span counts" do
      id = "agent-282-#{unquote(name)}"
      a = agent(id)
      :ok = Writer.flush()
      observation = obs()
      # fresh/4 already emitted spans; measure only the action under test
      for e <- EventLog.query(agent_id: id), do: EventLog.purge(e.provenance.agent_id)

      steps = %{
        perceive: {Perceive, %{observation: observation}},
        plan: Plan,
        sophisticated: {SophisticatedPlan, %{}},
        greedy: GreedyLoudest
      }

      raw =
        count_spans(fn ->
          Enum.reduce(unquote(actions), a, fn k, acc ->
            {acc, _} = ActiveInferenceAgent.cmd(acc, Map.fetch!(steps, k))
            acc
          end)
        end)

      assert raw != %{}
      assert persisted(id) == raw
    end
  end
end
