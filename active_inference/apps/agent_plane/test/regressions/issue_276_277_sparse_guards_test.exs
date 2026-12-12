defmodule AgentPlane.Regressions.Issue276277Test do
  @moduledoc """
  #276: the sparse ln B skipped `Math.log_eps`'s negative-probability guard.
  #277: sparse fast paths dropped a missing likelihood row and truncated width-mismatched beliefs.
  Plus a property test: on random models with exact zeros the sparse sweep equals the dense one.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M

  @moduletag issue: [276, 277]

  defp bundle(b) do
    %{
      a: [[0.9, 0.2], [0.1, 0.8]],
      b: %{go: b},
      c: [0.0, -1.0],
      d: [0.5, 0.5],
      e: nil,
      policies: [[:go]],
      horizon: 1,
      action_selection: :argmax
    }
  end

  defp sweep(bd, obs, opts \\ []),
    do: DT.sweep_state_beliefs(DT.fresh_beliefs(bd), bd.policies, bd.b, bd.a, obs, bd.d, 2, opts)

  describe "#276 negative B" do
    test "sweep, VFE and choose_action reject a negative transition probability" do
      bd = bundle([[0.9, 0.0], [-0.5, 1.0]])
      obs = [M.one_hot(2, 0)]
      assert_raise ArgumentError, ~r/negative probability/, fn -> sweep(bd, obs) end

      assert_raise ArgumentError, ~r/negative probability/, fn ->
        DT.variational_free_energy([[0.5, 0.5], [0.5, 0.5]], [:go], bd.b, bd.a, obs, bd.d)
      end

      assert_raise ArgumentError, ~r/negative probability/, fn ->
        DT.choose_action(bd, DT.fresh_beliefs(%{bd | b: %{go: [[0.9, 0.0], [0.5, 1.0]]}}), obs, 0)
      end
    end

    test "the exact path rejects it too" do
      bd = bundle([[0.9, 0.0], [-0.5, 1.0]])

      assert_raise ArgumentError, ~r/negative probability/, fn ->
        sweep(bd, [M.one_hot(2, 0)], inference_path: :marginal_message_passing)
      end
    end
  end

  describe "#277 missing rows / width mismatch" do
    test "a likelihood with a missing row for the observation raises (no silent drop)" do
      bd = bundle([[1.0, 0.0], [0.0, 1.0]])
      short_ln_a = [[-0.1, -2.3]]
      obs = [M.one_hot(2, 1)]
      assert_raise ArgumentError, ~r/likelihood/, fn -> sweep(bd, obs, ln_a: short_ln_a) end
      assert_raise ArgumentError, ~r/likelihood/, fn -> sweep(bd, obs, ln_a: []) end

      assert_raise ArgumentError, ~r/likelihood/, fn ->
        DT.variational_free_energy([[0.5, 0.5], [0.5, 0.5]], [:go], bd.b, bd.a, obs, bd.d,
          ln_a: short_ln_a
        )
      end
    end

    test "an observation vector of the wrong width raises" do
      bd = bundle([[1.0, 0.0], [0.0, 1.0]])
      assert_raise ArgumentError, ~r/likelihood/, fn -> sweep(bd, [M.one_hot(3, 1)]) end
    end

    test "a belief chain of the wrong width raises instead of being truncated" do
      bd = bundle([[1.0, 0.0], [0.0, 1.0]])
      obs = [M.one_hot(2, 0)]

      for width <- [1, 3] do
        chain = [List.duplicate(1.0 / width, width), List.duplicate(1.0 / width, width)]

        assert_raise ArgumentError, ~r/width/, fn ->
          DT.sweep_state_beliefs(%{0 => chain}, bd.policies, bd.b, bd.a, obs, bd.d, 2, [])
        end
      end
    end
  end

  describe "property: sparse == dense on random models" do
    defp rand_col(n),
      do:
        M.normalise(
          for(_ <- 1..n, do: if(:rand.uniform() < 0.4, do: 0.0, else: :rand.uniform()))
          |> then(&if(Enum.sum(&1) == 0.0, do: [1.0 | tl(&1)], else: &1))
        )

    defp rand_mat(rows, cols) do
      cs = for _ <- 1..cols, do: rand_col(rows)
      for r <- 0..(rows - 1), do: Enum.map(cs, &Enum.at(&1, r))
    end

    defp dense_sweep(chain, policy, b, a, obs, d, passes) do
      ll0 = M.matvec(M.transpose(M.log_eps_mat(a)), hd(obs))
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

    test "60 random models with exact zeros (mean-field path)" do
      :rand.seed(:exsss, {11, 22, 33})

      for _ <- 1..60 do
        n = Enum.random(2..5)
        no = Enum.random(2..6)
        a = rand_mat(no, n)
        b = %{x: rand_mat(n, n), y: rand_mat(n, n)}
        d = M.normalise(for _ <- 1..n, do: :rand.uniform())
        policies = [[:x, :y], [:y, :y]]
        obs = [M.one_hot(no, Enum.random(0..(no - 1)))]
        bd = %{a: a, b: b, d: d, policies: policies, horizon: 2}
        be = DT.fresh_beliefs(bd)

        swept =
          DT.sweep_state_beliefs(be, policies, b, a, obs, d, 3, inference_path: :mean_field_vmp)

        for {policy, pi} <- Enum.with_index(policies) do
          ref = dense_sweep(be[pi], policy, b, a, obs, d, 3)

          for {s_new, s_ref} <- Enum.zip(swept[pi], ref), {x, y} <- Enum.zip(s_new, s_ref) do
            assert_in_delta x, y, 1.0e-9
          end
        end
      end
    end
  end
end
