defmodule AgentPlane.Regressions.Issue8LearningPathsTest do
  @moduledoc """
  #8 (last part): B learning only ran in the pure Episode path. `Step` (the canonical
  tick) never called it and supervised/attached agents had no way to run learners.
  """
  use ExUnit.Case, async: false

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder, JidoInstance, Runtime}
  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB, Step}
  alias SharedContracts.{Blanket, ObservationPacket}

  @moduletag issue: [8]

  defp bundle(blanket, learning?) do
    BundleBuilder.for_maze(
      width: 3,
      height: 1,
      start_idx: 0,
      goal_idx: 2,
      walls: [],
      blanket: blanket,
      horizon: 2,
      policy_depth: 2,
      learning_enabled: learning?,
      action_selection: :argmax
    )
  end

  defp packet(blanket) do
    ObservationPacket.new(%{
      t: 0,
      channels: %{goal_cue: :unknown, tile: :start, wall_hit: :clear},
      world_run_id: "i8",
      terminal?: false,
      blanket: blanket
    })
  end

  test "Step learns B (credited to the previous tick's action) when learning is enabled" do
    blanket = Blanket.maze_default()
    agent = ActiveInferenceAgent.fresh("i8-step", bundle(blanket, true), blanket, goal_idx: 2)

    {a1, _} = ActiveInferenceAgent.cmd(agent, {Step, %{observation: packet(blanket)}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, {Step, %{observation: packet(blanket)}})

    counts = Map.get(a2.state.bundle, :dirichlet_b_counts, %{})
    assert map_size(counts) >= 1
    assert Map.has_key?(a2.state.bundle, :dirichlet_a_counts)
  end

  test "Step leaves B alone when learning is disabled" do
    blanket = Blanket.maze_default()
    agent = ActiveInferenceAgent.fresh("i8-off", bundle(blanket, false), blanket, goal_idx: 2)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Step, %{observation: packet(blanket)}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, {Step, %{observation: packet(blanket)}})
    refute Map.has_key?(a2.state.bundle, :dirichlet_b_counts)
  end

  test "Runtime.learn runs the learners on a supervised agent" do
    JidoInstance.list_agents() |> Enum.each(fn {id, _} -> Runtime.stop_agent(id) end)
    blanket = Blanket.maze_default()
    b = bundle(blanket, true)

    spec = %{
      agent_id: "i8-sup",
      spec_id: "spec-i8",
      bundle: b,
      blanket: blanket,
      goal_idx: 2
    }

    {:ok, id, _pid} = Runtime.start_agent(spec)
    on_exit(fn -> Runtime.stop_agent(id) end)

    {:ok, _} = Runtime.perceive(id, packet(blanket))
    {:ok, _} = Runtime.plan(id)
    {:ok, _, _} = Runtime.act(id)
    assert {:ok, _} = Runtime.learn(id, DirichletUpdateA)
    {:ok, st} = Runtime.state(id)
    assert Map.has_key?(st.agent.state.bundle, :dirichlet_a_counts)

    assert {:ok, _} = Runtime.learn(id, DirichletUpdateB)
    assert {:error, {:unsupported_learner, String}} = Runtime.learn(id, String)
  end
end
