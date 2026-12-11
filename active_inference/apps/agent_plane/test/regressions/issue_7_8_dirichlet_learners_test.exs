defmodule AgentPlane.Regressions.Issue78Test do
  @moduledoc """
  #7: DirichletUpdateA discarded the bundle's A (uniform prior) and ignored
  `learning_enabled`. #8: DirichletUpdateB credited the NEWLY chosen action with
  the transition produced by the PREVIOUS action, and also discarded B[a].
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}
  alias AgentPlane.ActiveInferenceAgent
  alias AgentPlane.BundleBuilder.Meadow
  alias SharedContracts.Blanket

  @moduletag issue: [7, 8]

  defp agent(learning?) do
    bundle =
      Meadow.simple(width: 4, height: 4, preferred_token: :t1)
      |> Map.put(:learning_enabled, learning?)

    ActiveInferenceAgent.fresh("dir-78", bundle, Blanket.meadow_default())
  end

  defp put_state(agent, kv),
    do:
      Enum.reduce(kv, agent, fn {k, v}, a ->
        put_in(a, [Access.key!(:state), Access.key!(k)], v)
      end)

  defp onehot(n, i), do: for(j <- 0..(n - 1), do: if(j == i, do: 1.0, else: 0.0))

  test "A: disabled learning is a no-op (no counts, A untouched)" do
    ag = agent(false)

    {ag2, _} =
      ActiveInferenceAgent.cmd(
        ag,
        {DirichletUpdateA, %{prior_concentration: 1.0, learning_rate: 1.0}}
      )

    assert ag2.state.bundle.a == ag.state.bundle.a
    refute Map.has_key?(ag2.state.bundle, :dirichlet_a_counts)
  end

  test "A: columns of states with no posterior mass keep the hand-built likelihood" do
    ag = agent(true)
    n_obs = length(ag.state.bundle.a)
    n_states = length(hd(ag.state.bundle.a))

    ag =
      put_state(ag, obs_history: [onehot(n_obs, 7)], marginal_state_belief: onehot(n_states, 3))

    {ag2, _} =
      ActiveInferenceAgent.cmd(
        ag,
        {DirichletUpdateA, %{prior_concentration: 1.0, learning_rate: 1.0}}
      )

    old = ag.state.bundle.a
    new = ag2.state.bundle.a

    for s <- 0..(n_states - 1), s != 3 do
      old_col = Enum.map(old, &Enum.at(&1, s))
      new_col = Enum.map(new, &Enum.at(&1, s))
      Enum.zip(old_col, new_col) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-2 end)
    end
  end

  test "B: the transition is credited to the PREVIOUS tick's action, not last_action" do
    ag = agent(true)
    n = length(ag.state.bundle.d)
    params = %{prior_concentration: 1.0, learning_rate: 1.0}

    # tick 0: at state 2, chose :move_east (will produce the next transition)
    t0 = put_state(ag, marginal_state_belief: onehot(n, 2), last_action: :move_east)
    {t0, _} = ActiveInferenceAgent.cmd(t0, {DirichletUpdateB, params})

    # tick 1: now at state 5, but the agent has just chosen :move_west.
    t1 = put_state(t0, marginal_state_belief: onehot(n, 5), last_action: :move_west)
    {t1, _} = ActiveInferenceAgent.cmd(t1, {DirichletUpdateB, params})

    counts = t1.state.bundle.dirichlet_b_counts
    assert Map.keys(counts) == [:move_east]
    refute Map.has_key?(counts, :move_west)
  end

  test "B: existing B[a] is the prior (untouched columns keep their structure)" do
    ag = agent(true)
    n = length(ag.state.bundle.d)
    params = %{prior_concentration: 1.0, learning_rate: 1.0}
    t0 = put_state(ag, marginal_state_belief: onehot(n, 2), last_action: :move_east)
    {t0, _} = ActiveInferenceAgent.cmd(t0, {DirichletUpdateB, params})
    t1 = put_state(t0, marginal_state_belief: onehot(n, 5), last_action: :move_east)
    {t1, _} = ActiveInferenceAgent.cmd(t1, {DirichletUpdateB, params})

    old = Map.fetch!(ag.state.bundle.b, :move_east)
    new = Map.fetch!(t1.state.bundle.b, :move_east)

    # column 9 got no evidence, so it must still equal the original column
    old_col = Enum.map(old, &Enum.at(&1, 9))
    new_col = Enum.map(new, &Enum.at(&1, 9))
    Enum.zip(old_col, new_col) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-2 end)
  end

  test "B: disabled learning is a no-op" do
    ag = agent(false)
    n = length(ag.state.bundle.d)
    t0 = put_state(ag, marginal_state_belief: onehot(n, 2), last_action: :move_east)

    {t0, _} =
      ActiveInferenceAgent.cmd(
        t0,
        {DirichletUpdateB, %{prior_concentration: 1.0, learning_rate: 1.0}}
      )

    assert t0.state.bundle == ag.state.bundle
  end
end
