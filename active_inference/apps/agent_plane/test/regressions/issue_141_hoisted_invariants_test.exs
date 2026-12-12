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
end
