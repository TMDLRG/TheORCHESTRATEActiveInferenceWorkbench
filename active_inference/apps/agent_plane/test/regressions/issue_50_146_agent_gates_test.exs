defmodule AgentPlane.Regressions.Issue50And146AgentGatesTest do
  @moduledoc """
  Agent-level gates registered in `active_inference/docs/decisions/audit-50-146-inference.md`.

  #146: on the optional mean-field path Perceive (cap 4) and Plan (3 more passes) left
  different beliefs in 189 of 200 random models. Now Perceive stamps its sweep and Plan
  scores those very chains when nothing it would sweep with has changed.
  #50: the KL action reports the exact value; Plan records F_exact (report-only).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.Actions.{Perceive, Plan}
  alias AgentPlane.Skills.KLDivergence

  @moduletag issue: [50, 146]

  defmodule Pass do
    @moduledoc false
    def to_obs_vector(v), do: v
  end

  defp dist(n, sharp) do
    v = for _ <- 1..n, do: :math.pow(:rand.uniform() + 1.0e-6, sharp)
    s = Enum.sum(v)
    Enum.map(v, &(&1 / s))
  end

  defp mat(rows, cols, sharp), do: M.transpose(for _ <- 1..cols, do: dist(rows, sharp))

  defp rand_bundle(sharp, path) do
    %{
      a: mat(3, 3, sharp),
      b: %{x: mat(3, 3, sharp), y: mat(3, 3, sharp)},
      c: Enum.map(dist(3, 2.0), &:math.log/1),
      d: dist(3, 2.0),
      e: nil,
      policies: [[:x, :y], [:y, :x], [:x, :x], [:y, :y]],
      horizon: 2,
      action_selection: :argmax,
      obs_adapter: Pass,
      inference_path: path
    }
  end

  defp state(bundle) do
    %{
      agent_id: "g146",
      bundle: bundle,
      beliefs: %{},
      obs_history: [],
      t: -1,
      policy_posterior: [],
      marginal_state_belief: bundle.d,
      prior_state_belief: [],
      prior_for_t: -1,
      world_run_id: nil
    }
  end

  defp perceive(st, obs) do
    {:ok, params} = Perceive.validate_params(%{observation: obs})
    {:ok, r} = Perceive.run(params, %{state: st})
    Map.merge(st, r)
  end

  defp max_diff(b1, b2) do
    for {k, chain} <- b1,
        {s1, s2} <- Enum.zip(chain, b2[k]),
        {x, y} <- Enum.zip(s1, s2),
        reduce: 0.0,
        do: (acc -> max(acc, abs(x - y)))
  end

  test "Perceive's default cap is the library cap" do
    {:ok, params} = Perceive.validate_params(%{observation: [1.0]})
    assert params.n_iters == DT.inference_max_iters()
  end

  test "T146a/T146e: mean-field Perceive then Plan leave the same chains; converged chains sit within 1e-5 of the fixed point" do
    :rand.seed(:exsss, {146, 2, 3})

    for _ <- 1..100 do
      b = rand_bundle(1.0, :mean_field_vmp)
      o = for i <- 0..2, do: if(i == :rand.uniform(3) - 1, do: 1.0, else: 0.0)
      st = perceive(state(b), o)
      stamp = st.inference_stamp
      {:ok, pl} = Plan.run(%{}, %{state: st})

      if stamp.converged? do
        # Construction check: Plan scored Perceive's chains as they are.
        assert pl.beliefs === st.beliefs

        model = DT.apply_precision(b)

        reference =
          DT.sweep_state_beliefs(
            st.beliefs,
            b.policies,
            model.b,
            model.a,
            [o],
            st.prior_state_belief,
            3_000,
            inference_path: :mean_field_vmp
          )

        assert max_diff(st.beliefs, reference) <= 1.0e-5
      else
        assert stamp.passes == DT.inference_max_iters()
      end
    end
  end

  test "stamp negative controls: a changed A or B, another tick, or no convergence re-sweeps; a C swap does not" do
    :rand.seed(:exsss, {146, 9, 9})
    b = rand_bundle(1.0, :mean_field_vmp)
    st = perceive(state(b), [1.0, 0.0, 0.0])
    assert st.inference_stamp.converged?
    prior = AgentPlane.Prior.for_planning(st)
    with_prior = fn s -> %{s.bundle | d: AgentPlane.Prior.for_planning(s)} end

    assert {:scored_as_is, _} = Plan.warm_mode(st, with_prior.(st), prior)

    c_swapped = put_in(st, [:bundle, :c], Enum.reverse(b.c))
    assert {:scored_as_is, _} = Plan.warm_mode(c_swapped, with_prior.(c_swapped), prior)

    a_changed = put_in(st, [:bundle, :a], mat(3, 3, 1.0))
    assert :resweep = Plan.warm_mode(a_changed, with_prior.(a_changed), prior)

    b_changed = put_in(st, [:bundle, :b, :x], mat(3, 3, 1.0))
    assert :resweep = Plan.warm_mode(b_changed, with_prior.(b_changed), prior)

    other_tick = %{st | prior_for_t: st.t - 1}
    assert :resweep = Plan.warm_mode(other_tick, %{b | d: prior}, prior)

    not_converged = put_in(st, [:inference_stamp, :converged?], false)
    assert :resweep = Plan.warm_mode(not_converged, with_prior.(not_converged), prior)
  end

  test "the default exact path is not stamped and keeps re-sweeping as before" do
    :rand.seed(:exsss, {146, 4, 4})
    b = rand_bundle(1.0, :marginal_message_passing)
    st = perceive(state(b), [0.0, 1.0, 0.0])
    assert st.inference_stamp == nil
    assert :resweep = Plan.warm_mode(st, %{b | d: st.prior_state_belief}, st.prior_state_belief)
  end

  test "Plan records F_exact next to F; on Birdsong (no tiny or zero entries) they agree within the floor leak" do
    b = AgentPlane.BundleBuilder.Birdsong.build([])
    n = length(b.d)
    obs = ActiveInferenceCore.Math.one_hot(length(b.a), 3)

    st =
      perceive(
        %{state(b) | agent_id: "bird"} |> Map.put(:bundle, Map.put(b, :obs_adapter, Pass)),
        obs
      )

    {:ok, pl} = Plan.run(%{}, %{state: st})
    assert length(pl.last_f_exact) == length(pl.last_f)

    for {fe, f} <- Enum.zip(pl.last_f_exact, pl.last_f) do
      assert abs(fe - f) <= n * (b.horizon + 1) * 1.0e-16 * 707.6
    end
  end

  test "arm (iii): the KL action reports +infinity for disjoint support, and it survives JSON" do
    assert {:ok, %{kl: :infinity}} = KLDivergence.run(%{q: [1.0, 0.0], p: [0.0, 1.0]}, %{})
    assert Jason.encode!(%{kl: :infinity}) == ~s({"kl":"infinity"})

    {:ok, %{kl: kl}} = KLDivergence.run(%{q: [0.3, 0.7], p: [0.6, 0.4]}, %{})
    assert_in_delta kl, M.kl([0.3, 0.7], [0.6, 0.4]), 1.0e-12
    # compute/2 (inside EFE) stays floored and finite.
    assert_in_delta KLDivergence.compute([1.0, 0.0], [0.0, 1.0]), 36.84, 0.01
  end
end
