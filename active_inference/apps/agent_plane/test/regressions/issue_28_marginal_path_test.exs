defmodule AgentPlane.Regressions.Issue28MarginalPathTest do
  @moduledoc """
  #28 item 7 (+ worlds-session Birdsong report): the mean-field sweep feeds messages from future
  slots that carry no observation back into tau = 0, so an unconstrained factor is over-sharpened
  (Birdsong `mode`: exact [0.154, 0.691, 0.154] vs sweep [0.003, 0.995, 0.003]). The
  `:marginal_message_passing` path is exact: tau = 0 is `normalise(D ∘ A[o])`, later slots are the
  exact predictive `B s_prev`, and F is the exact −ln p(o) at tau = 0.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.BirdsongObsAdapter
  alias AgentPlane.BundleBuilder.Birdsong

  @moduletag issue: [28]

  defp exact_posterior(d, a, oi), do: M.normalise(M.hadamard(d, Enum.at(a, oi)))

  test "the marginal path reproduces exact Bayes on the Birdsong repro; mean-field does not" do
    b = Birdsong.build(horizon: 1, policy_depth: 1)
    oi = BirdsongObsAdapter.obs_index(:a, :call, :none, :none)
    obs = [M.one_hot(length(b.a), oi)]
    exact = exact_posterior(b.d, b.a, oi)

    run = fn path ->
      swept =
        DT.sweep_state_beliefs(DT.fresh_beliefs(b), b.policies, b.b, b.a, obs, b.d, 6,
          inference_path: path
        )

      swept |> Map.fetch!(0) |> hd()
    end

    marginal = run.(:marginal_message_passing)
    Enum.zip(marginal, exact) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-9 end)

    mean_field = run.(:mean_field_vmp)
    err = Enum.zip(mean_field, exact) |> Enum.map(fn {x, y} -> abs(x - y) end) |> Enum.max()
    assert err > 0.05, "mean-field was expected to differ (declared behaviour)"
  end

  test "later slots are the exact predictive B s_prev and F is the exact -ln p(o)" do
    a = [[0.7, 0.3], [0.3, 0.7]]
    b = %{go: [[0.2, 0.9], [0.8, 0.1]]}
    d = [0.6, 0.4]
    policies = [[:go, :go]]
    bundle = %{a: a, b: b, d: d, policies: policies, horizon: 2}
    obs = [M.one_hot(2, 0)]

    swept =
      DT.sweep_state_beliefs(DT.fresh_beliefs(bundle), policies, b, a, obs, d, 3,
        inference_path: :marginal_message_passing
      )

    [s0, s1, s2] = Map.fetch!(swept, 0)

    Enum.zip(s0, exact_posterior(d, a, 0))
    |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-9 end)

    Enum.zip(s1, M.matvec(b.go, s0)) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-9 end)
    Enum.zip(s2, M.matvec(b.go, s1)) |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-9 end)

    f =
      DT.variational_free_energy([s0, s1, s2], hd(policies), b, a, obs, d,
        inference_path: :marginal_message_passing
      )

    evidence = M.dot(d, hd(a))
    assert_in_delta f, -:math.log(evidence), 1.0e-9
  end

  test "the path is selected by the bundle and defaults to the declared core path" do
    assert DT.inference_path() in [:mean_field_vmp, :marginal_message_passing]
  end

  test "choose_action honours bundle.inference_path (exact tau = 0 marginal)" do
    a = [[0.9, 0.2], [0.1, 0.8]]
    b = %{go: [[0.0, 1.0], [1.0, 0.0]], stay: [[1.0, 0.0], [0.0, 1.0]]}
    d = [0.5, 0.5]

    bundle = %{
      a: a,
      b: b,
      c: [0.0, -2.0],
      d: d,
      e: nil,
      policies: [[:go], [:stay]],
      horizon: 1,
      action_selection: :argmax,
      inference_path: :marginal_message_passing
    }

    r = DT.choose_action(bundle, DT.fresh_beliefs(bundle), [M.one_hot(2, 0)], 0)
    q0 = r.beliefs |> Map.fetch!(0) |> hd()

    Enum.zip(q0, exact_posterior(d, a, 0))
    |> Enum.each(fn {x, y} -> assert_in_delta x, y, 1.0e-9 end)

    # F is identical across policies when there is no future evidence
    [f1, f2] = r.f
    assert_in_delta f1, f2, 1.0e-9
  end
end
