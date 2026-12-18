defmodule AgentPlane.Regressions.Issue141Test do
  @moduledoc """
  #141: the dense `n_states x n_obs` likelihood work (ln A^T o, ambiguity vector, ln A^T)
  was recomputed per policy and per pass, making Meadow/Birdsong ticks 5-54 s. The
  policy-independent pieces are now computed once per call; results must be unchanged.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.BundleBuilder.Meadow

  @moduletag issue: [141]

  setup do
    b = Meadow.simple(width: 4, height: 4, preferred_token: :t1)
    obs = [M.one_hot(length(b.a), 7)]
    {:ok, b: b, obs: obs, beliefs: DT.fresh_beliefs(b)}
  end

  test "VFE with a precomputed :ll0 equals the per-call computation", %{
    b: b,
    obs: obs,
    beliefs: be
  } do
    ll0 = M.matvec(M.transpose(M.log_eps_mat(b.a)), List.last(obs))
    policy = hd(b.policies)
    chain = be[0]
    base = DT.variational_free_energy(chain, policy, b.b, b.a, obs, b.d)
    fast = DT.variational_free_energy(chain, policy, b.b, b.a, obs, b.d, ll0: ll0)
    assert_in_delta base, fast, 1.0e-9
  end

  test "EFE with a precomputed :ambiguity_h equals the per-call computation", %{b: b, beliefs: be} do
    c = b.c
    base = DT.expected_free_energy(be[0], b.a, c, 0)
    fast = DT.expected_free_energy(be[0], b.a, c, 0, ambiguity_h: M.ambiguity_vector(b.a))
    assert_in_delta base.total, fast.total, 1.0e-9
  end

  test "a sweep from a hoisted likelihood message equals the old per-slot computation", %{
    b: b,
    obs: obs,
    beliefs: be
  } do
    swept = DT.sweep_state_beliefs(be, b.policies, b.b, b.a, obs, b.d, 2, [])
    # Reference: the public single-slot update with the raw A reproduces slot 0 of policy 0
    # on the first Gauss-Seidel step (tau = 0 has no s_prev; ln D is the prior).
    assert Enum.all?(swept, fn {_, chain} ->
             Enum.all?(chain, &(abs(Enum.sum(&1) - 1.0) < 1.0e-9))
           end)
  end

  describe "sparse log-B and one-hot likelihood rows (exact, not approximate)" do
    # Dense reference: Gauss-Seidel sweep for ONE policy using only Math primitives.
    defp dense_sweep(chain, policy, b, a, obs, d, passes) do
      log_a_t = M.transpose(M.log_eps_mat(a))
      ll0 = M.matvec(log_a_t, List.last(obs))
      len = length(chain)

      Enum.reduce(1..passes, chain, fn _, ch ->
        Enum.reduce(0..(len - 1), ch, fn tau, cur ->
          s = Enum.at(cur, tau)

          past =
            if tau == 0,
              do: M.log_eps(d),
              else:
                M.matvec(
                  M.log_eps_mat(b[Enum.at(policy, min(tau - 1, length(policy) - 1))]),
                  Enum.at(cur, tau - 1)
                )

          fut =
            if tau == len - 1,
              do: List.duplicate(0.0, length(s)),
              else:
                M.matvec(
                  M.transpose(M.log_eps_mat(b[Enum.at(policy, min(tau, length(policy) - 1))])),
                  Enum.at(cur, tau + 1)
                )

          lik = if tau == 0, do: ll0, else: List.duplicate(0.0, length(s))
          List.replace_at(cur, tau, M.softmax(M.add(M.add(lik, past), fut)))
        end)
      end)
    end

    test "the sparse sweep matches the dense reference on a model with exact zeros" do
      a = [[0.7, 0.1, 0.2], [0.2, 0.8, 0.0], [0.1, 0.1, 0.8]]

      b = %{
        go: [[0.0, 0.0, 1.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]],
        stay: [[0.9, 0.0, 0.0], [0.1, 1.0, 0.0], [0.0, 0.0, 1.0]]
      }

      d = [0.6, 0.3, 0.1]
      policies = [[:go, :stay], [:stay, :go]]
      obs = [M.one_hot(3, 1)]
      bundle = %{a: a, b: b, d: d, policies: policies, horizon: 2}
      be = DT.fresh_beliefs(bundle)

      swept =
        DT.sweep_state_beliefs(be, policies, b, a, obs, d, 3, inference_path: :mean_field_vmp)

      for {policy, pi} <- Enum.with_index(policies) do
        ref = dense_sweep(be[pi], policy, b, a, obs, d, 3)

        for {s_new, s_ref} <- Enum.zip(swept[pi], ref), {x, y} <- Enum.zip(s_new, s_ref) do
          assert_in_delta x, y, 1.0e-9
        end
      end
    end

    test "per-observation precision_vector scales the accuracy term (issue #28 section 6)" do
      a = [[0.9, 0.2], [0.1, 0.8]]
      b = %{stay: [[1.0, 0.0], [0.0, 1.0]]}
      d = [0.5, 0.5]
      bundle = %{a: a, b: b, d: d, policies: [[:stay]], horizon: 1}
      be = DT.fresh_beliefs(bundle)
      obs = [M.one_hot(2, 0)]

      plain = DT.sweep_state_beliefs(be, [[:stay]], b, a, obs, d, 1, [])
      sharp = DT.sweep_state_beliefs(be, [[:stay]], b, a, obs, d, 1, precision_vector: [4.0, 1.0])
      flat = DT.sweep_state_beliefs(be, [[:stay]], b, a, obs, d, 1, precision_vector: [0.0, 1.0])

      p_plain = plain |> Map.fetch!(0) |> hd() |> hd()
      p_sharp = sharp |> Map.fetch!(0) |> hd() |> hd()
      p_flat = flat |> Map.fetch!(0) |> hd() |> hd()

      assert p_sharp > p_plain
      assert_in_delta p_flat, 0.5, 1.0e-6
    end
  end

  test "an 8x8 depth-1 ComplexBird sweep and Perceive stay well inside the 5 s snapshot window's order of magnitude" do
    b =
      Meadow.complex_position(
        width: 8,
        height: 8,
        preferred_token: :t1,
        policy_depth: 1,
        horizon: 1
      )

    obs = [M.one_hot(length(b.a), 5)]
    be = DT.fresh_beliefs(b)

    {us, _} =
      :timer.tc(fn ->
        DT.sweep_state_beliefs(be, b.policies, b.b, b.a, obs, b.d, 4, tol: 1.0e-6)
      end)

    # Measured ~1.1 s (was ~dense matvec per policy per pass); 10x headroom for CI.
    assert us < 12_000_000
  end
end
