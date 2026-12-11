defmodule AgentPlane.Regressions.Issue10Test do
  @moduledoc """
  #10: Perceive and Plan inferred under different models: Perceive swept the
  raw A/B for 8 iterations, Plan swept the precision-weighted A/B for 3. With
  gamma_a/gamma_b set, one tick used two generative models; and the learned-A
  path (`inference_log_a`) ignored gamma_a entirely.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.Actions.{Perceive, Plan}

  @moduletag issue: [10]

  defmodule IdentityAdapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp bundle(extra) do
    a = [[0.7, 0.3], [0.3, 0.7]]
    b = %{stay: [[0.9, 0.1], [0.1, 0.9]]}
    policies = [[:stay], [:stay]] |> Enum.take(1)

    Map.merge(
      %{
        a: a,
        b: b,
        c: [0.0, 0.0],
        d: [0.5, 0.5],
        e: [1.0],
        policies: policies,
        horizon: 1,
        obs_adapter: IdentityAdapter,
        action_selection: :argmax
      },
      Map.new(extra)
    )
  end

  defp tick(bundle) do
    state = %{
      bundle: bundle,
      beliefs: DT.fresh_beliefs(bundle),
      obs_history: [],
      marginal_state_belief: [],
      t: 0
    }

    {:ok, p} = Perceive.run(%{observation: %{obs: [1.0, 0.0]}, n_iters: 200}, %{state: state})
    state2 = Map.merge(state, p)
    {:ok, pl} = Plan.run(%{}, %{state: state2})
    {p.beliefs, pl.beliefs}
  end

  defp max_diff(b1, b2) do
    for {k, chain} <- b1, {s1, s2} <- Enum.zip(chain, b2[k]), {x, y} <- Enum.zip(s1, s2) do
      abs(x - y)
    end
    |> Enum.max()
  end

  for gamma <- [1.0, 3.0] do
    test "Perceive then Plan leave the same posterior (gamma_a=#{gamma}, gamma_b=#{gamma})" do
      {perceived, planned} = tick(bundle(gamma_a: unquote(gamma), gamma_b: unquote(gamma)))
      assert max_diff(perceived, planned) < 1.0e-5
    end
  end

  test "precision actually changes the posterior (the knob is not inert)" do
    {p1, _} = tick(bundle(gamma_a: 1.0))
    {p3, _} = tick(bundle(gamma_a: 3.0))
    assert max_diff(p1, p3) > 1.0e-3
  end

  test "inference_log_a applies gamma_a to the learned expected log" do
    counts = [[8.0, 2.0], [2.0, 8.0]]
    base = %{learning_enabled: true, dirichlet_a_counts: counts}

    ln1 = DT.inference_log_a(Map.put(base, :gamma_a, 1.0))
    ln4 = DT.inference_log_a(Map.put(base, :gamma_a, 4.0))

    refute ln1 == ln4

    # Each column of exp(ln_a) is a distribution under gamma_a, and sharper.
    for col <- M.transpose(ln4),
        do: assert_in_delta(Enum.sum(Enum.map(col, &:math.exp/1)), 1.0, 1.0e-9)

    assert :math.exp(hd(hd(ln4))) > :math.exp(hd(hd(ln1)))
  end

  test "n_iters = 0 performs no sweeps (descending-range guard, #28 item 4)" do
    bundle = bundle([])
    beliefs = DT.fresh_beliefs(bundle)

    assert DT.sweep_state_beliefs(
             beliefs,
             bundle.policies,
             bundle.b,
             bundle.a,
             [[1.0, 0.0]],
             bundle.d,
             0
           ) ==
             beliefs
  end
end
