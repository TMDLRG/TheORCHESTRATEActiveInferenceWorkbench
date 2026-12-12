defmodule AgentPlane.Regressions.Issue28MathBatchTest do
  @moduledoc """
  #28 remaining items: wall-hit likelihood factor, empty vocabulary, skill/API
  validation, GeneralizedFilter zero steps, free-dynamics exact inference path.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.BundleBuilder
  alias AgentPlane.ExactInference
  alias AgentPlane.Skills.{GeneralizedFilter, VariationalFreeEnergy}

  @moduletag issue: [28]

  defp maze(opts) do
    BundleBuilder.for_maze(
      Keyword.merge(
        [
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: %{action_vocabulary: [:move_north, :move_south]},
          horizon: 1,
          policy_depth: 1
        ],
        opts
      )
    )
  end

  test "#2: wall-hit likelihood is the action-averaged blocked frequency (no 0.5 factor)" do
    # Corner tile 0 of an open 3x3: north and west are blocked => 2 of 4 moves.
    b = maze([])
    n_obs = length(b.a)
    # P(hit | s=0) = sum over obs with hit bit set of A[o][0]
    p_hit =
      for o <- 0..(n_obs - 1), rem(div(o, 10), 2) == 1, reduce: 0.0 do
        acc -> acc + Enum.at(Enum.at(b.a, o), 0)
      end

    assert_in_delta p_hit, 2 / 4, 1.0e-6
  end

  test "#6: an empty action vocabulary is rejected by the builder" do
    assert_raise ArgumentError, ~r/action/, fn ->
      maze(blanket: %{action_vocabulary: []})
    end
  end

  test "#3: C and E lengths are validated before they can truncate or crash choose_action" do
    b = maze([])
    beliefs = DT.fresh_beliefs(b)
    obs = [List.replace_at(List.duplicate(0.0, length(b.a)), 0, 1.0)]

    assert_raise ArgumentError, ~r/habit|E/, fn ->
      DT.choose_action(%{b | e: [0.5, 0.5, 0.5]}, beliefs, obs, -1)
    end

    assert_raise ArgumentError, ~r/C|preference/, fn ->
      DT.choose_action(%{b | c: []}, beliefs, obs, -1)
    end
  end

  test "#8: VFE skill rejects unequal lengths; log_eps rejects negatives; softmax survives extremes" do
    assert {:error, _} = VariationalFreeEnergy.run(%{q: [0.5, 0.5], log_p_xy: [0.0]}, %{})
    assert_raise ArgumentError, fn -> M.log_eps([-1.0, 0.0, 1.0]) end
    assert [p0, p1] = M.softmax([1.0e308, -1.0e308])
    assert_in_delta p0, 1.0, 1.0e-12
    assert_in_delta p1, 0.0, 1.0e-12
  end

  test "#8: policy_posterior rejects a non-positive temperature" do
    assert_raise ArgumentError, ~r/temperature/, fn ->
      DT.policy_posterior([0.0, 1.0], [0.0, 1.0], nil, temperature: 0.0)
    end
  end

  test "#5: GeneralizedFilter.trajectory(steps: 0) is empty" do
    assert GeneralizedFilter.trajectory(fn _ -> 0.0 end, steps: 0) == []
  end

  test "#9: the documented free-dynamics path works (actions == [] with :default_action)" do
    bundle = %{a: [[1.0, 0.0], [0.0, 1.0]], b: %{stay: [[1.0, 0.0], [0.0, 1.0]]}, d: [1.0, 0.0]}
    obs = [[1.0, 0.0], [1.0, 0.0], [1.0, 0.0]]
    assert is_float(ExactInference.log_evidence(bundle, obs, [], default_action: :stay))
    assert [_, _, _] = ExactInference.posterior_exact(bundle, obs, [], default_action: :stay)
  end

  test "#9: VFE/PC/GF diagnostics are computed at the returned means (post-update f)" do
    alias AgentPlane.Actions.PredictiveCodingPass, as: PC

    {:ok, r} =
      PC.run(%{observation: 1.0, mu1: 0.0, mu2: 0.0, pi1: 1.0, pi2: 1.0, learning_rate: 0.1}, %{})

    expected =
      0.5 * 1.0 * (1.0 - r.mu1) * (1.0 - r.mu1) + 0.5 * 1.0 * (r.mu1 - r.mu2) * (r.mu1 - r.mu2)

    assert_in_delta r.f_total, expected, 1.0e-12
  end
end
