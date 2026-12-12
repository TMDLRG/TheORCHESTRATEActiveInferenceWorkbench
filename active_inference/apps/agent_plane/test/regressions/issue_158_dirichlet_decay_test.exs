defmodule AgentPlane.Regressions.Issue158DirichletDecayTest do
  use ExUnit.Case, async: true
  @moduletag issue: [158]

  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB, Perceive}
  alias AgentPlane.BundleBuilder
  alias SharedContracts.{Blanket, ObservationPacket}

  defp bundle do
    BundleBuilder.for_maze(
      width: 3,
      height: 1,
      start_idx: 0,
      goal_idx: 2,
      walls: [],
      blanket: Blanket.maze_default(),
      horizon: 1,
      policy_depth: 1,
      learning_enabled: true,
      action_selection: :argmax
    )
  end

  defp obs(i) do
    ObservationPacket.new(%{
      t: i,
      channels: %{
        wall_north: :wall,
        wall_south: :wall,
        wall_east: :open,
        wall_west: :wall,
        goal_cue: :east,
        tile: :start,
        wall_hit: :clear
      },
      world_run_id: "d",
      terminal?: false,
      blanket: Blanket.maze_default()
    })
  end

  defp counts_after(decay, n) do
    agent = ActiveInferenceAgent.fresh("d", bundle(), Blanket.maze_default())

    Enum.reduce(1..n, agent, fn i, ag ->
      {a1, _} = ActiveInferenceAgent.cmd(ag, {Perceive, %{observation: obs(i)}})
      {a2, _} = ActiveInferenceAgent.cmd(a1, {DirichletUpdateA, %{decay: decay}})
      a2
    end).state.bundle.dirichlet_a_counts
    |> List.flatten()
    |> Enum.sum()
  end

  test "decay < 1 bounds the total count; decay 1 keeps accumulating" do
    n = 25
    assert counts_after(1.0, n) > counts_after(0.8, n) + 1.0
    # steady state of c <- g*c + 1 is 1/(1-g) per unit mass added; the total stays bounded
    assert counts_after(0.8, n) < counts_after(0.8, 2 * n) * 1.05
  end

  test "decay is validated for both learners" do
    for bad <- [0.0, -0.5, 1.5] do
      agent = ActiveInferenceAgent.fresh("d", bundle(), Blanket.maze_default())
      {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs(1)}})
      assert {_, _} = ActiveInferenceAgent.cmd(a1, {DirichletUpdateA, %{decay: bad}})
      assert {:error, _} = Jido.Exec.run(DirichletUpdateA, %{decay: bad}, %{state: a1.state})
      assert {:error, _} = Jido.Exec.run(DirichletUpdateB, %{decay: bad}, %{state: a1.state})
    end
  end
end
