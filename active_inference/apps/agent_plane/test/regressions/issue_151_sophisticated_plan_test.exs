defmodule AgentPlane.Regressions.Issue151Test do
  @moduledoc """
  #151: `SophisticatedPlan` discarded Perceive's posterior (always started from
  `fresh_beliefs`), so for an identical policy set it could pick a different
  action than `Plan` on the same state.
  #152: beam pruning scored prefixes with the RAW A/B, not the precision-weighted
  model `choose_action` scores under (and, historically, a stale start `D`).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.Actions.{Plan, SophisticatedPlan}
  alias AgentPlane.BundleBuilder

  @moduletag issue: [151, 152]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp rand_col(n), do: M.normalise(for _ <- 1..n, do: :rand.uniform() + 0.05)

  defp rand_mat(rows, cols) do
    cs = for _ <- 1..cols, do: rand_col(rows)
    for r <- 0..(rows - 1), do: Enum.map(cs, &Enum.at(&1, r))
  end

  defp model(extra) do
    actions = [:swap, :stay]

    Map.merge(
      %{
        a: [[0.9, 0.2], [0.1, 0.8]],
        b: %{swap: [[0.0, 1.0], [1.0, 0.0]], stay: [[1.0, 0.0], [0.0, 1.0]]},
        c: [0.0, -3.0],
        d: [1.0, 0.0],
        e: nil,
        actions: actions,
        policies: BundleBuilder.enumerate_policies(actions, 2),
        horizon: 2,
        policy_depth: 2,
        obs_adapter: Adapter,
        action_selection: :argmax
      },
      extra
    )
  end

  defp state(bundle, extra \\ %{}) do
    Map.merge(
      %{
        bundle: bundle,
        beliefs: DT.fresh_beliefs(bundle),
        obs_history: [[1.0, 0.0], [0.0, 1.0]],
        marginal_state_belief: [1.0, 0.0],
        last_action: :swap,
        t: 1
      },
      extra
    )
  end

  defp max_diff(b1, b2),
    do: b1 |> Enum.zip(b2) |> Enum.map(fn {x, y} -> abs(x - y) end) |> Enum.max()

  test "SophisticatedPlan == Plan on the same state when the policy set is identical" do
    :rand.seed(:exsss, {7, 8, 9})

    mismatches =
      for i <- 1..60, reduce: [] do
        acc ->
          bundle =
            model(%{
              a: rand_mat(2, 2),
              b: %{swap: rand_mat(2, 2), stay: rand_mat(2, 2)},
              c: [:rand.uniform() * -3.0, :rand.uniform() * -3.0],
              d: rand_col(2)
            })

          # Run Perceive's posterior forward first so state.beliefs is non-trivial.
          st = state(bundle)

          pre =
            DT.sweep_state_beliefs(
              st.beliefs,
              bundle.policies,
              bundle.b,
              bundle.a,
              st.obs_history,
              AgentPlane.Prior.predictive(st),
              8,
              tol: DT.inference_tol()
            )

          st = %{st | beliefs: pre}

          {:ok, p} = Plan.run(%{}, %{state: st})

          {:ok, s} =
            SophisticatedPlan.run(
              %{horizon: 2, tree_policy: "exhaustive", beam_width: 8, discount: 0.95},
              %{state: st}
            )

          if p.last_action == s.last_action and
               max_diff(p.marginal_state_belief, s.marginal_state_belief) < 1.0e-4,
             do: acc,
             else: [{i, p.last_action, s.last_action} | acc]
      end

    assert mismatches == []
  end

  test "beam pruning scores under the precision-weighted model (gamma_a > 1)" do
    # Raw-model beam and precision-weighted beam must differ when gamma_a != 1;
    # the kept prefix has to be the one the precision-weighted model prefers.
    bundle =
      model(%{
        a: [[0.6481, 0.5123], [0.3519, 0.4877]],
        b: %{swap: [[0.3, 0.8], [0.7, 0.2]], stay: [[0.8, 0.3], [0.2, 0.7]]},
        c: [0.0, -2.0],
        d: [0.5, 0.5],
        gamma_a: 6.629,
        gamma_b: 3.290
      })

    st = state(bundle, %{marginal_state_belief: [0.5, 0.5], last_action: nil})
    params = %{horizon: 2, tree_policy: "beam", beam_width: 1, discount: 0.95}
    {:ok, r} = SophisticatedPlan.run(params, %{state: st})

    # Reference: exhaustive search under the same (precision-weighted) model picks
    # the best policy by choose_action; a width-1 beam must keep a prefix scored
    # under that same model, so scoring must see gamma. We assert the scorer API.
    scored =
      SophisticatedPlan.score_prefixes(st, params, [
        [:swap, :swap],
        [:swap, :stay],
        [:stay, :swap],
        [:stay, :stay]
      ])

    raw =
      SophisticatedPlan.score_prefixes(
        put_in(st.bundle.gamma_a, 1.0) |> then(&put_in(&1.bundle.gamma_b, 1.0)),
        params,
        [[:swap, :swap], [:swap, :stay], [:stay, :swap], [:stay, :stay]]
      )

    assert scored != raw
    assert r.last_action in [:swap, :stay]
  end

  test "beam pruning at t >= 1 scores from the predictive prior, not the start D" do
    # Start D puts all mass on state 0; the predictive prior says state 1.
    bundle = model(%{a: [[0.9, 0.5], [0.1, 0.5]], c: [0.0, -2.0], d: [1.0, 0.0]})
    st = state(bundle, %{marginal_state_belief: [0.0, 1.0], last_action: :stay})
    params = %{horizon: 2, tree_policy: "beam", beam_width: 1, discount: 0.95}

    prefixes = [[:swap, :swap], [:swap, :stay], [:stay, :swap], [:stay, :stay]]
    scored = SophisticatedPlan.score_prefixes(st, params, prefixes)

    # Same state but start D == predictive prior must score identically.
    st2 = %{st | bundle: %{st.bundle | d: [0.0, 1.0]}}
    assert scored == SophisticatedPlan.score_prefixes(st2, params, prefixes)
  end
end
