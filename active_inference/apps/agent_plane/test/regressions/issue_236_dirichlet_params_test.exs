defmodule AgentPlane.Regressions.Issue236Test do
  @moduledoc """
  #236: negative concentration / rate corrupted counts (negative probabilities), and a
  fresh agent (Reset) kept the previous episode's marginal/action in the bundle so the first
  B update wrote a phantom transition. (Parameter plumbing from specs was already fixed on
  master: SpecCompiler `learner_params`.)
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder.Meadow}
  alias SharedContracts.Blanket

  @moduletag issue: [236]

  defp agent do
    bundle =
      Meadow.simple(width: 4, height: 4, preferred_token: :t1) |> Map.put(:learning_enabled, true)

    ActiveInferenceAgent.fresh("i236", bundle, Blanket.meadow_default())
  end

  for {mod, name} <- [{DirichletUpdateA, "A"}, {DirichletUpdateB, "B"}],
      {params, label} <- [
        {%{prior_concentration: -1.0, learning_rate: 1.0}, "negative concentration"},
        {%{prior_concentration: 0.0, learning_rate: 1.0}, "zero concentration"},
        {%{prior_concentration: 1.0, learning_rate: -1.0}, "negative learning rate"}
      ] do
    test "#{name}: #{label} is rejected with a validation error" do
      ag = agent()
      n = length(ag.state.bundle.d)

      ag =
        put_in(
          ag,
          [Access.key!(:state), Access.key!(:marginal_state_belief)],
          for(i <- 0..(n - 1), do: if(i == 1, do: 1.0, else: 0.0))
        )

      {_, dirs} = ActiveInferenceAgent.cmd(ag, {unquote(mod), unquote(Macro.escape(params))})
      assert Enum.any?(List.wrap(dirs), &match?(%Jido.Agent.Directive.Error{}, &1))
    end
  end

  test "a fresh agent drops the previous episode's transition memory (no phantom B transition)" do
    stale =
      agent().state.bundle
      |> Map.put(:prev_marginal_state_belief, [0.0, 1.0])
      |> Map.put(:prev_action, :move_east)

    fresh = ActiveInferenceAgent.fresh("i236b", stale, Blanket.meadow_default())
    refute Map.has_key?(fresh.state.bundle, :prev_marginal_state_belief)
    refute Map.has_key?(fresh.state.bundle, :prev_action)
  end

  test "learning_rate 0 is allowed and leaves counts at the seed" do
    ag = agent()
    n_obs = length(ag.state.bundle.a)

    ag =
      put_in(ag, [Access.key!(:state), Access.key!(:obs_history)], [
        for(i <- 0..(n_obs - 1), do: if(i == 2, do: 1.0, else: 0.0))
      ])

    {ag2, _} =
      ActiveInferenceAgent.cmd(
        ag,
        {DirichletUpdateA, %{prior_concentration: 1.0, learning_rate: 0.0}}
      )

    assert Map.has_key?(ag2.state.bundle, :dirichlet_a_counts)
  end
end
