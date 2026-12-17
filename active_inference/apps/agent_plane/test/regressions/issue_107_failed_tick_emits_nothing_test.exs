defmodule AgentPlane.Regressions.Issue107FailedTickEmitsNothingTest do
  @moduledoc """
  #107: a failed tick still emitted a world action once the agent had one good tick
  behind it. The action was the previous tick's, left in the state. `Step` did so without
  reporting any error.
  """
  use ExUnit.Case, async: false

  alias AgentPlane.Actions.{Act, BeginEpisode, Perceive, Plan, Step}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder, Runtime}
  alias Jido.Agent.Directive
  alias SharedContracts.{Blanket, ObservationPacket}

  @moduletag issue: 107
  @moduletag :capture_log

  defmodule Fails do
    @moduledoc false
    use Jido.Action, name: "fails", schema: []
    def run(_params, _context), do: {:error, Jido.Error.execution_error("no plan")}
  end

  defp bundle(extra) do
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
    |> Map.merge(extra)
  end

  defp obs(t \\ 0) do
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

  defp fresh(extra \\ %{}),
    do: ActiveInferenceAgent.fresh("a107", bundle(extra), Blanket.maze_default())

  # One good tick behind it: t = 0 and an action in the state.
  defp warmed do
    {agent, directives} =
      ActiveInferenceAgent.cmd(fresh(), [{Perceive, %{observation: obs()}}, Plan, Act])

    assert kinds(directives) == [:emit]
    assert {agent.state.t, agent.state.last_action} != {-1, nil}
    agent
  end

  defp kinds(directives) do
    Enum.map(List.wrap(directives), fn
      %Directive.Emit{} -> :emit
      %Directive.Error{} -> :error
    end)
  end

  defp acted(agent), do: Map.take(agent.state, [:t, :last_action, :telemetry, :obs_history])

  for {name, perceive} <- [
        {"no observation", Perceive},
        {"an unreadable observation", {Perceive, %{observation: :garbage}}}
      ] do
    test "cmd/2 with #{name}: one error, no action, agent unchanged" do
      for agent <- [fresh(), warmed()] do
        {after_agent, directives} =
          ActiveInferenceAgent.cmd(agent, [unquote(Macro.escape(perceive)), Plan, Act])

        assert kinds(directives) == [:error]
        assert acted(after_agent) == acted(agent)
      end
    end
  end

  test "a failure between Perceive and Act also ends the tick" do
    {agent, directives} =
      ActiveInferenceAgent.cmd(warmed(), [{Perceive, %{observation: obs(1)}}, Fails, Act])

    assert kinds(directives) == [:error]
    assert agent.state.t == 1
    assert length(agent.state.telemetry) == 1
  end

  test "Step with an unreadable observation is an error, not a repeated action" do
    for agent <- [fresh(), warmed()] do
      {after_agent, directives} =
        ActiveInferenceAgent.cmd(agent, {Step, %{observation: :garbage}})

      assert kinds(directives) == [:error]
      assert acted(after_agent) == acted(agent)
    end
  end

  test "Step still acts on a good observation, before and after a bad one" do
    {a1, d1} = ActiveInferenceAgent.cmd(fresh(), {Step, %{observation: obs(0)}})
    {a2, d2} = ActiveInferenceAgent.cmd(a1, {Step, %{observation: :garbage}})
    {a3, d3} = ActiveInferenceAgent.cmd(a2, {Step, %{observation: obs(1)}})

    assert Enum.map([d1, d2, d3], &kinds/1) == [[:emit], [:error], [:emit]]
    assert {a1.state.t, a2.state.t, a3.state.t} == {0, 0, 1}
  end

  test "a learner that fails after Act is reported beside the action" do
    {agent, directives} =
      ActiveInferenceAgent.cmd(fresh(%{learning_enabled: true}), {Step, %{observation: obs()}})

    assert kinds(directives) == [:emit]

    # What the B learner remembers of the last tick; perception and planning do not read it.
    broken = put_in(agent.state.bundle.prev_marginal_state_belief, :garbage)
    {agent, directives} = ActiveInferenceAgent.cmd(broken, {Step, %{observation: obs(1)}})

    assert kinds(directives) == [:emit, :error]
    assert agent.state.t == 1
  end

  test "sent one by one, Act refuses to repeat the action of the last observation" do
    {a1, d1} = ActiveInferenceAgent.cmd(warmed(), {Perceive, %{observation: :garbage}})
    {a2, d2} = ActiveInferenceAgent.cmd(a1, Plan)
    {a3, d3} = ActiveInferenceAgent.cmd(a2, Act)

    assert Enum.map([d1, d2, d3], &kinds/1) == [[:error], [], [:error]]
    assert length(a3.state.telemetry) == 1

    # A new observation makes it act again.
    {_, d4} = ActiveInferenceAgent.cmd(a3, [{Perceive, %{observation: obs(1)}}, Plan, Act])
    assert kinds(d4) == [:emit]
  end

  test "a new episode starts again at t = 0 and may act there" do
    {agent, []} = ActiveInferenceAgent.cmd(warmed(), BeginEpisode)

    {agent, directives} =
      ActiveInferenceAgent.cmd(agent, [{Perceive, %{observation: obs()}}, Plan, Act])

    assert {agent.state.t, kinds(directives)} == {0, [:emit]}
  end

  describe "an agent in its AgentServer" do
    setup do
      id = "a107-#{System.unique_integer([:positive])}"
      blanket = Blanket.maze_default()

      {:ok, ^id, _pid} =
        Runtime.start_agent(%{agent_id: id, bundle: bundle(%{}), blanket: blanket})

      on_exit(fn -> Runtime.stop_agent(id) end)
      %{id: id}
    end

    defp acted_ticks(id) do
      {:ok, server} = Runtime.state(id)
      length(server.agent.state.telemetry)
    end

    test "Runtime reports the failed Perceive, and Act emits nothing", %{id: id} do
      assert {:ok, _} = Runtime.perceive(id, obs())
      assert {:ok, _} = Runtime.plan(id)
      assert {:ok, _, action} = Runtime.act(id)
      assert action != nil

      unreadable = %{obs(1) | channels: :garbage}
      assert {:error, %{__exception__: true}} = Runtime.perceive(id, unreadable)
      assert {:ok, _} = Runtime.plan(id)
      assert {:error, %{__exception__: true}} = Runtime.act(id)
      assert acted_ticks(id) == 1

      # The failure is of that call only.
      assert {:ok, _} = Runtime.perceive(id, obs(1))
      assert {:ok, _} = Runtime.plan(id)
      assert {:ok, _, _} = Runtime.act(id)
      assert acted_ticks(id) == 2
    end

    test "the step signal with an unreadable observation emits nothing", %{id: id} do
      step = fn observation ->
        Jido.AgentServer.call(
          Runtime.whereis(id),
          Jido.Signal.new!(%{
            type: "active_inference.step",
            source: "/test",
            data: %{observation: observation}
          }),
          30_000
        )
      end

      {:ok, _} = step.(obs())
      assert acted_ticks(id) == 1
      {:ok, _} = step.(:garbage)
      assert acted_ticks(id) == 1
    end
  end
end
