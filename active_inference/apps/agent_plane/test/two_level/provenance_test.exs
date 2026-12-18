Code.require_file("../support/two_level_helper.exs", __DIR__)

defmodule AgentPlane.TwoLevel.ProvenanceTest do
  @moduledoc """
  Both levels' equation events keep the agent's id
  (`docs/decisions/l5-two-level-model.md`, section 7.3).

  The upper step runs the engine on the upper model, under an id of its own
  (`<bundle id>/upper`). Left alone, the telemetry bus would treat a second bundle id
  inside one agent's action as another agent's work and drop the agent id; with the lower
  bundle's id the two levels' counts would be merged into one. `HierarchicalPlan` gives the
  upper step a telemetry scope of its own.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{HierarchicalPlan, Perceive}
  alias AgentPlane.Telemetry.Bus
  alias AgentPlane.TwoLevelFixture, as: Fixture
  alias WorldModels.EventLog
  alias WorldModels.EventLog.Writer
  alias WorldPlane.{Engine, Worlds}

  @moduletag :capture_log

  setup do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    start_supervised!(Writer)
    _ = Bus.attach()
    :ok
  end

  test "the upper step's equation events carry the agent id and the upper model's id; the lower level's stay as they are" do
    maze = Worlds.corridor_turns()
    id = "two-level-provenance"
    agent = maze |> Fixture.bundle() |> Fixture.agent(maze, id)
    lower = agent.state.bundle_id
    assert is_binary(lower)

    {:ok, world} = Engine.start_link(maze: maze, blanket: Fixture.blanket(maze))
    obs = Engine.current_observation(world)
    :ok = Engine.stop(world)

    {perceived, []} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    :ok = Writer.flush()
    for e <- EventLog.query(agent_id: id), do: EventLog.purge(e.provenance.agent_id)

    {planned, []} = ActiveInferenceAgent.cmd(perceived, HierarchicalPlan)
    assert planned.state.upper.ran?
    :ok = Writer.flush()

    events = EventLog.query(agent_id: id, type: "equation.evaluated")
    by_bundle = Enum.group_by(events, & &1.provenance.bundle_id)

    # Two models, one agent: every event of either level is this agent's.
    assert by_bundle |> Map.keys() |> Enum.sort() == Enum.sort([lower, lower <> "/upper"])
    assert Enum.all?(events, &(&1.provenance.agent_id == id))

    names = fn bundle ->
      by_bundle |> Map.fetch!(bundle) |> Enum.map(& &1.data.fn_name) |> Enum.uniq()
    end

    # The upper step is the engine's own choose_action, with its look-ahead.
    assert :choose_action in names.(lower <> "/upper")
    assert :cost_to_go in names.(lower <> "/upper")
    assert :choose_action in names.(lower)

    count = fn bundle ->
      by_bundle
      |> Map.fetch!(bundle)
      |> Enum.filter(&(&1.data.fn_name == :choose_action))
      |> Enum.map(& &1.data.count)
      |> Enum.sum()
    end

    # One planning call per level, not two merged into one.
    assert count.(lower <> "/upper") == 1
    assert count.(lower) == 1

    # No event of this action is left without an agent.
    orphans =
      for e <- EventLog.query(type: "equation.evaluated"),
          e.provenance.bundle_id in [lower, lower <> "/upper"],
          e.provenance.agent_id != id,
          do: e

    assert orphans == []
  end
end
