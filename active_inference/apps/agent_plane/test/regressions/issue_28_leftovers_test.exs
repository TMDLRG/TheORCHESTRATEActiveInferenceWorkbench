defmodule AgentPlane.Regressions.Issue28LeftoversTest do
  @moduledoc """
  #28 leftovers: BirdMeadow dims contract, Act packet t, bounded obs_history, O(n) Dirichlet
  renormalisation, and the declared (pinned) mean-field saturation of near-deterministic B.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.Actions.{Act, DirichletUpdateA, DirichletUpdateB, Perceive}
  alias WorldPlane.Worlds.BirdMeadow

  @moduletag issue: [28]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  test "§6: BirdMeadow.dims/0 honours the contract (n_states is :any, never 0)" do
    assert %{n_obs: 1000, n_states: :any} = BirdMeadow.dims()
  end

  test "§9: Act's signal t equals the tick index the action was chosen at" do
    state = %{
      last_action: :stay,
      t: 0,
      last_planned_t: 0,
      agent_id: "t",
      blanket: SharedContracts.Blanket.meadow_default(),
      policy_posterior: [1.0],
      last_f: [0.0],
      last_g: [0.0],
      marginal_state_belief: [1.0],
      last_policy_best_idx: 0,
      telemetry: [],
      spec_id: nil,
      bundle_id: nil,
      family_id: nil,
      verification_status: :verified_against_source
    }

    assert {:ok, _, %{signal: %{data: %{t: 0}}}} = Act.run(%{dispatch: nil}, %{state: state})
  end

  test "§9: obs_history is a bounded window and t stays exact past the window" do
    b = %{
      a: [[0.7, 0.3], [0.3, 0.7]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, 0.0],
      d: [0.5, 0.5],
      e: [1.0],
      policies: [[:stay]],
      horizon: 1,
      obs_adapter: Adapter,
      action_selection: :argmax
    }

    st =
      Enum.reduce(
        1..100,
        %{
          bundle: b,
          beliefs: DT.fresh_beliefs(b),
          obs_history: [],
          marginal_state_belief: b.d,
          t: -1
        },
        fn _, st ->
          {:ok, params} = Perceive.validate_params(%{observation: %{obs: [1.0, 0.0]}})
          {:ok, out} = Perceive.run(params, %{state: st})
          Map.merge(st, out)
        end
      )

    assert length(st.obs_history) == 64
    assert st.t == 99
  end

  test "§9: Dirichlet renormalisation keeps columns stochastic (O(n) column sums)" do
    a = [[0.9, 0.2, 0.3], [0.1, 0.8, 0.7]]
    bundle = %{a: a, learning_enabled: true}

    state = %{
      bundle: bundle,
      obs_history: [[1.0, 0.0]],
      marginal_state_belief: [0.2, 0.5, 0.3],
      telemetry: [],
      agent_id: "x"
    }

    {:ok, %{bundle: %{a: new_a}}} =
      DirichletUpdateA.run(%{prior_concentration: 1.0, learning_rate: 1.0}, %{state: state})

    for col <- M.transpose(new_a), do: assert_in_delta(Enum.sum(col), 1.0, 1.0e-9)
    _ = DirichletUpdateB
  end

  test "§7 (declared behaviour): with a deterministic B the mean-field sweep saturates; it is NOT exact Bayes" do
    # Exact Bayes for B = I, one observation, D = [.6, .4], A = [[.7,.3],[.3,.7]] is
    # posterior ∝ D ∘ A[o]. The mean-field expected-log message (ln 0 floored) makes the
    # chain agree with itself and the sweep concentrates; this is the declared
    # `:mean_field_vmp` path (see DiscreteTime.inference_path/0) and is pinned here so a
    # change is deliberate.
    a = [[0.7, 0.3], [0.3, 0.7]]
    b = %{stay: [[1.0, 0.0], [0.0, 1.0]]}
    d = [0.6, 0.4]
    bundle = %{a: a, b: b, d: d, policies: [[:stay]], horizon: 1}
    obs = [M.one_hot(2, 0)]

    swept =
      DT.sweep_state_beliefs(DT.fresh_beliefs(bundle), [[:stay]], b, a, obs, d, 8,
        tol: 1.0e-9,
        inference_path: :mean_field_vmp
      )

    q0 = swept |> Map.fetch!(0) |> hd()
    exact = M.normalise(M.hadamard(d, hd(a)))

    assert DT.inference_path() == :marginal_message_passing
    assert hd(q0) > hd(exact)
    assert_in_delta Enum.sum(q0), 1.0, 1.0e-9
  end
end
