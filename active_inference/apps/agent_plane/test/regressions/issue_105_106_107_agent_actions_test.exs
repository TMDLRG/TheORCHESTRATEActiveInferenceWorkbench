defmodule AgentPlane.Regressions.Issue105106107Test do
  @moduledoc """
  #105 GreedyLoudest was blind to observations (planned from the prior D).
  #106 ContinuousStep restarted the filter every call and accepted dt <= 0.
  #107 the documented `[Perceive, Plan, Act]` tick emitted an action after a
  failed (observation-less) Perceive.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.{Act, ContinuousStep, GreedyLoudest, Perceive, Plan}
  alias AgentPlane.ActiveInferenceAgent
  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias SharedContracts.Blanket

  @moduletag issue: [105, 106, 107]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp bundle do
    %{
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
  end

  defp agent do
    b = bundle()

    ActiveInferenceAgent.new(
      state: %{
        agent_id: "t",
        bundle: b,
        blanket: Blanket.meadow_default(),
        beliefs: DT.fresh_beliefs(b),
        marginal_state_belief: b.d
      }
    )
  end

  test "#105: GreedyLoudest reacts to the perceived observation" do
    pick = fn obs ->
      {a1, _} = ActiveInferenceAgent.cmd(agent(), {Perceive, %{observation: %{obs: obs}}})
      {a2, _} = ActiveInferenceAgent.cmd(a1, GreedyLoudest)
      {a2.state.last_action, a2.state.marginal_state_belief}
    end

    {act0, _m0} = pick.([1.0, 0.0])
    {act1, _m1} = pick.([0.0, 1.0])
    assert act0 != act1
  end

  test "#106: ContinuousStep carries x/v/t across ticks and rejects dt <= 0" do
    {:ok, r1} =
      ContinuousStep.run(
        %{y: 1.0, t: 0.0, dt: 0.05, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, x: nil, v: nil},
        %{}
      )

    {:ok, r2} =
      ContinuousStep.run(
        %{y: 1.0, t: r1.t, dt: 0.05, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, x: nil, v: nil},
        %{state: r1}
      )

    assert r2.x > r1.x, "second tick must continue from the first tick's x, not restart"

    for bad <- [0.0, -0.05] do
      assert {:error, %Jido.Error.ValidationError{}} =
               ContinuousStep.run(
                 %{y: 1.0, t: 0.0, dt: bad, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, x: nil, v: nil},
                 %{}
               )
    end
  end

  test "#107: bare [Perceive, Plan, Act] emits nothing; the documented observation form works" do
    {failed, dirs} = ActiveInferenceAgent.cmd(agent(), [Perceive, Plan, Act])
    assert failed.state.t == -1
    refute Enum.any?(List.wrap(dirs), &match?(%Jido.Agent.Directive.Emit{}, &1))

    {ok, dirs2} =
      ActiveInferenceAgent.cmd(agent(), [
        {Perceive, %{observation: %{obs: [1.0, 0.0]}}},
        Plan,
        Act
      ])

    assert ok.state.t == 0
    assert Enum.any?(List.wrap(dirs2), &match?(%Jido.Agent.Directive.Emit{}, &1))
  end

  test "#107: run_chain halts at the first failing action and never emits" do
    {ag, dirs, status} = ActiveInferenceAgent.run_chain(agent(), [Perceive, Plan, Act])
    assert {:halted, _} = status
    assert ag.state.t == -1
    assert ag.state.last_action == nil
    refute Enum.any?(dirs, &match?(%Jido.Agent.Directive.Emit{}, &1))

    {ok, dirs2, :ok} =
      ActiveInferenceAgent.run_chain(agent(), [
        {Perceive, %{observation: %{obs: [1.0, 0.0]}}},
        Plan,
        Act
      ])

    assert ok.state.t == 0
    assert Enum.any?(dirs2, &match?(%Jido.Agent.Directive.Emit{}, &1))
  end

  test "#58: ContinuousStep differences y across ticks so pi_f / velocity are live" do
    p = %{y: 1.0, t: 0.0, dt: 0.05, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, x: nil, v: nil}
    {:ok, r1} = ContinuousStep.run(p, %{})
    {:ok, r2} = ContinuousStep.run(%{p | y: 2.0, t: r1.t}, %{state: r1})
    assert r2.v != 0.0
  end
end
