defmodule AgentPlane.Regressions.Issue107ActNeedsCurrentPlanTest do
  @moduledoc """
  #107 leftover: `Act` refused a second emission per observation, but not an action
  planned for an earlier one. After a good tick, a Perceive that succeeds followed by a
  Plan that fails (or never runs) left the previous tick's action in the state, and a
  caller that then sent `Act` on its own emitted it for the new observation.

  Every planner now records the observation its plan is for (`:last_planned_t`), and
  `Act` refuses unless that is the current one.
  """
  use ExUnit.Case, async: false

  alias AgentPlane.Actions.{Act, BeginEpisode, GreedyLoudest, Perceive, Plan, SophisticatedPlan}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder, Runtime}
  alias Jido.Agent.Directive
  alias SharedContracts.{Blanket, ObservationPacket}

  @moduletag issue: 107
  @moduletag :capture_log

  defmodule FailingPlan do
    @moduledoc false
    use Jido.Action, name: "failing_plan", schema: []
    def run(_params, _context), do: {:error, Jido.Error.execution_error("no plan")}
  end

  defp bundle do
    BundleBuilder.for_maze(
      width: 3,
      height: 3,
      start_idx: 0,
      goal_idx: 8,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 2,
      policy_depth: 2,
      action_selection: :argmax
    )
  end

  defp obs(t) do
    ObservationPacket.new(%{
      t: t,
      world_run_id: "r",
      terminal?: false,
      blanket: Blanket.maze_default(),
      channels: %{
        wall_north: :wall,
        wall_south: :open,
        wall_east: :open,
        wall_west: :wall,
        goal_cue: :east,
        tile: :start,
        wall_hit: :clear
      }
    })
  end

  defp fresh, do: ActiveInferenceAgent.fresh("a107p", bundle(), Blanket.maze_default())

  defp kinds(directives) do
    Enum.map(List.wrap(directives), fn
      %Directive.Emit{} -> :emit
      %Directive.Error{} -> :error
    end)
  end

  # The directive wraps the action's error ("Instruction failed"); the reason is inside.
  defp error_text([%Directive.Error{} = directive]), do: inspect(directive, limit: :infinity)

  # One good tick (t = 0) behind it, then a successful Perceive of the next observation.
  defp perceived_after_one_tick do
    {agent, d0} =
      ActiveInferenceAgent.cmd(fresh(), [{Perceive, %{observation: obs(0)}}, Plan, Act])

    assert kinds(d0) == [:emit]
    assert agent.state.last_planned_t == 0

    {agent, d1} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs(1)}})
    assert kinds(d1) == []
    assert {agent.state.t, agent.state.last_planned_t} == {1, 0}
    assert agent.state.last_action != nil
    agent
  end

  test "Plan fails after a good Perceive: Act sent on its own emits nothing" do
    agent = perceived_after_one_tick()

    {agent, d_plan} = ActiveInferenceAgent.cmd(agent, FailingPlan)
    assert kinds(d_plan) == [:error]

    {after_act, d_act} = ActiveInferenceAgent.cmd(agent, Act)
    assert kinds(d_act) == [:error]
    assert error_text(d_act) =~ "without a plan for t = 1"
    assert length(after_act.state.telemetry) == 1
    assert after_act.state.last_acted_t == 0
  end

  test "a real Plan failure (a broken preference vector) leaves Act refusing" do
    agent = perceived_after_one_tick()
    broken = put_in(agent.state.bundle.c, :garbage)

    {agent, d_plan} = ActiveInferenceAgent.cmd(broken, Plan)
    assert kinds(d_plan) == [:error]
    assert agent.state.last_planned_t == 0

    {after_act, d_act} = ActiveInferenceAgent.cmd(agent, Act)
    assert kinds(d_act) == [:error]
    assert length(after_act.state.telemetry) == 1
  end

  test "no Plan at all for the new observation: Act refuses" do
    {after_act, d_act} = ActiveInferenceAgent.cmd(perceived_after_one_tick(), Act)
    assert kinds(d_act) == [:error]
    assert length(after_act.state.telemetry) == 1
  end

  test "a Plan for the new observation makes Act emit it, once" do
    {agent, []} = ActiveInferenceAgent.cmd(perceived_after_one_tick(), Plan)
    assert agent.state.last_planned_t == 1

    {agent, d_act} = ActiveInferenceAgent.cmd(agent, Act)
    assert kinds(d_act) == [:emit]
    assert [%Directive.Emit{signal: %{data: %{t: 1}}}] = d_act

    {_, d_again} = ActiveInferenceAgent.cmd(agent, Act)
    assert kinds(d_again) == [:error]
  end

  test "every planner records the observation its plan is for" do
    for planner <- [
          Plan,
          {SophisticatedPlan, %{horizon: 2, tree_policy: "beam", beam_width: 4}},
          GreedyLoudest
        ] do
      {agent, directives} =
        ActiveInferenceAgent.cmd(perceived_after_one_tick(), [planner, Act])

      assert kinds(directives) == [:emit], inspect(planner)
      assert {agent.state.last_planned_t, agent.state.last_acted_t} == {1, 1}
    end
  end

  test "a new episode forgets the last plan" do
    {agent, []} = ActiveInferenceAgent.cmd(perceived_after_one_tick(), BeginEpisode)
    assert agent.state.last_planned_t == -1

    {agent, d} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs(0)}})
    assert kinds(d) == []
    assert kinds(elem(ActiveInferenceAgent.cmd(agent, Act), 1)) == [:error]
  end

  describe "an agent in its AgentServer" do
    setup do
      id = "a107p-#{System.unique_integer([:positive])}"

      {:ok, ^id, _pid} =
        Runtime.start_agent(%{agent_id: id, bundle: bundle(), blanket: Blanket.maze_default()})

      on_exit(fn -> Runtime.stop_agent(id) end)
      %{id: id}
    end

    test "act after a perceive with no plan is an error and emits nothing", %{id: id} do
      assert {:ok, _} = Runtime.perceive(id, obs(0))
      assert {:ok, _} = Runtime.plan(id)
      assert {:ok, _, _action} = Runtime.act(id)

      assert {:ok, _} = Runtime.perceive(id, obs(1))
      assert {:error, %{__exception__: true}} = Runtime.act(id)

      {:ok, server} = Runtime.state(id)
      assert length(server.agent.state.telemetry) == 1

      assert {:ok, _} = Runtime.plan(id)
      assert {:ok, _, _} = Runtime.act(id)
    end
  end
end
