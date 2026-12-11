defmodule ActiveInferenceCore.Regressions.Issue4Test do
  @moduledoc """
  #4: the state-belief sweep dropped the tau=0 prior D (past message was zero
  there), so `D` had no effect on inference while the VFE did include `ln D`.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [4]

  defp sweep(d, a, b, obs, n_iters, horizon \\ 1) do
    policies = [List.duplicate(:noop, horizon)]
    bm = %{noop: b}
    bundle = %{d: d, horizon: horizon, b: bm, policies: policies}
    beliefs = DT.fresh_beliefs(bundle)
    out = DT.sweep_state_beliefs(beliefs, policies, bm, a, [obs], d, n_iters)
    {out, bm, policies}
  end

  test "ambiguous likelihood: tau=0 posterior stays anchored to D (issue repro)" do
    a = [[0.5, 0.5], [0.5, 0.5]]
    b = [[0.5, 0.5], [0.5, 0.5]]
    {out, _, _} = sweep([1.0, 0.0], a, b, [1.0, 0.0], 1)
    [q0 | _] = out[0]
    assert_in_delta Enum.at(q0, 0), 1.0, 1.0e-6
  end

  test "informative likelihood cannot put mass on a state D excludes" do
    a = [[0.9, 0.1], [0.1, 0.9]]
    b = [[0.9, 0.1], [0.1, 0.9]]
    {out, _, _} = sweep([1.0, 0.0], a, b, [0.0, 1.0], 20)
    [q0 | _] = out[0]
    assert Enum.at(q0, 0) > 0.99, "q(s0)=#{inspect(q0)} puts mass on a zero-prior state"
  end

  test "with an uninformative future the posterior is exact Bayes: D ⊙ A^T o, normalised" do
    a = [[0.8, 0.3], [0.2, 0.7]]
    # Uniform B => the future message is constant, so q(s0) is exact Bayes.
    b = [[0.5, 0.5], [0.5, 0.5]]
    d = [0.7, 0.3]
    o = [0.0, 1.0]
    {out, _, _} = sweep(d, a, b, o, 5, 1)
    [q0 | _] = out[0]

    unnorm = Enum.zip_with([d, [0.2, 0.7]], fn [p, l] -> p * l end)
    z = Enum.sum(unnorm)
    expected = Enum.map(unnorm, &(&1 / z))
    Enum.zip(q0, expected) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-6 end)
  end

  test "different D values give different beliefs (temporal integration is not inert)" do
    a = [[0.6, 0.4], [0.4, 0.6]]
    b = [[0.8, 0.2], [0.2, 0.8]]
    {o1, _, _} = sweep([0.9, 0.1], a, b, [1.0, 0.0], 8)
    {o2, _, _} = sweep([0.1, 0.9], a, b, [1.0, 0.0], 8)
    refute o1[0] == o2[0]
    assert Enum.at(hd(o1[0]), 0) > Enum.at(hd(o2[0]), 0)
  end

  test "the swept chain does not have higher VFE than the unswept prior chain" do
    a = [[0.9, 0.1], [0.1, 0.9]]
    b = [[0.9, 0.1], [0.1, 0.9]]
    d = [0.6, 0.4]
    obs = [0.0, 1.0]
    {out, bm, policies} = sweep(d, a, b, obs, 30, 2)
    fresh = DT.fresh_beliefs(%{d: d, horizon: 2, b: bm, policies: policies})

    f_swept = DT.variational_free_energy(out[0], hd(policies), bm, a, [obs], d)
    f_fresh = DT.variational_free_energy(fresh[0], hd(policies), bm, a, [obs], d)
    assert f_swept <= f_fresh + 1.0e-9
    _ = M
  end
end
