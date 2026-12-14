defmodule ActiveInferenceCore.Regressions.PlannerSharedWorkTest do
  @moduledoc """
  The exhaustive planner scored every (policy, tau) slot from scratch, although
  policies that share a prefix share their predicted beliefs. At 1024 policies and
  121 states one Plan took about a minute. Each distinct predicted belief must be
  projected through A once, and the result must equal the per-policy computation.
  """
  # Call counting is global to the VM.
  use ExUnit.Case, async: false

  alias ActiveInferenceCore.DiscreteTime
  alias ActiveInferenceCore.Math, as: M

  @matvec {M, :matvec, 2}

  # 3 states, 2 actions, depth 3: 8 policies, 24 predicted slots, 14 distinct prefixes.
  defp bundle do
    actions = [:stay, :move]

    policies =
      for a <- actions, b <- actions, c <- actions, do: [a, b, c]

    %{
      a: [[0.8, 0.1, 0.1], [0.1, 0.8, 0.1], [0.1, 0.1, 0.8]],
      b: %{
        stay: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
        move: [[0.1, 0.0, 0.7], [0.7, 0.2, 0.0], [0.2, 0.8, 0.3]]
      },
      c: [-2.0, -1.0, -0.5],
      d: [0.6, 0.3, 0.1],
      e: nil,
      horizon: 3,
      policies: policies,
      actions: actions,
      action_selection: :argmax
    }
  end

  defp count_matvec(fun) do
    # Issue #339: tracing a module that is not loaded matches nothing and counts 0,
    # so the test depended on which tests had run before it.
    Code.ensure_loaded!(M)
    1 = :erlang.trace_pattern(@matvec, true, [:call_count])

    try do
      result = fun.()
      {:call_count, n} = :erlang.trace_info(@matvec, :call_count)
      {result, n}
    after
      :erlang.trace_pattern(@matvec, false, [:call_count])
    end
  end

  test "each distinct predicted belief is projected through A once" do
    obs = [[1.0, 0.0, 0.0]]

    {result, calls} = count_matvec(fn -> DiscreteTime.choose_action(bundle(), %{}, obs, 0) end)

    distinct =
      result.beliefs
      |> Map.values()
      |> Enum.flat_map(&tl/1)
      |> Enum.uniq()
      |> length()

    assert distinct < 24
    assert calls == distinct
  end

  test "sharing changes no number: G equals the per-policy computation" do
    bundle = bundle()

    result = DiscreteTime.choose_action(bundle, %{}, [[1.0, 0.0, 0.0]], 0)

    for {_policy, pi} <- Enum.with_index(bundle.policies) do
      chain = Map.fetch!(result.beliefs, pi)
      direct = DiscreteTime.expected_free_energy(chain, bundle.a, bundle.c, 0)

      assert Enum.at(result.efe_per_policy, pi) == direct
    end
  end

  test "the rollout matches the dense product exactly" do
    bundle = bundle()

    for policy <- bundle.policies do
      expected =
        Enum.scan(policy, bundle.d, fn action, s -> M.matvec(bundle.b[action], s) end)

      assert DiscreteTime.rollout_forward(bundle.d, policy, bundle.b, 3) == [bundle.d | expected]
    end
  end
end
