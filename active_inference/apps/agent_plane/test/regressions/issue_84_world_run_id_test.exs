defmodule AgentPlane.Regressions.Issue84WorldRunIdTest do
  @moduledoc """
  #84 — equation spans never carried `world_run_id` even when the observation that
  drove them did, so world-topic / EventLog queries omitted them. Perceive now
  records the observation's run id on the agent and the telemetry context carries
  it for Perceive / Plan / Act.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [84]
  @moduletag :capture_log

  alias AgentPlane.Actions.{Perceive, Plan}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Telemetry.Bus
  alias SharedContracts.Blanket
  alias WorldModels.EventLog
  alias WorldPlane.{Engine, Worlds}
  alias WorldModels.EventLog.Writer

  test "equation events from a tick are queryable by the observation's world_run_id" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    start_supervised!(Writer)
    _ = Bus.attach()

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

    agent = ActiveInferenceAgent.fresh("agent-84", bundle, blanket, goal_idx: 8)
    :ok = Writer.flush()
    for e <- EventLog.query(agent_id: "agent-84"), do: EventLog.purge(e.provenance.agent_id)

    {:ok, engine} = Engine.start_link(maze: Worlds.tiny_open_goal(), blanket: blanket)
    obs = Engine.current_observation(engine)
    run_id = Engine.peek(engine).run_id

    {agent, _} = ActiveInferenceAgent.cmd(agent, [{Perceive, %{observation: obs}}, Plan])
    :ok = Writer.flush()

    assert agent.state.world_run_id == run_id

    events = EventLog.query(world_run_id: run_id, type: "equation.evaluated")
    assert events != []
    assert Enum.all?(events, &(&1.provenance.agent_id == "agent-84"))
    assert Enum.all?(events, &is_binary(&1.provenance.equation_id))
  end
end
