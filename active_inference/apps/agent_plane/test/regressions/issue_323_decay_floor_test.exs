defmodule AgentPlane.Regressions.Issue323Test do
  @moduledoc """
  #323: decay had no floor, so repeated updates underflowed the counts of every
  state without new evidence to 0.0, leaving all-zero A / B columns. Forgetting
  must lower confidence, not erase the column's distribution.
  """
  use ExUnit.Case, async: true
  @moduletag issue: [323]

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}

  @a [[0.8, 0.3], [0.2, 0.7]]
  @b [[0.9, 0.4], [0.1, 0.6]]
  @params %{prior_concentration: 1.0, learning_rate: 1.0, decay: 0.01}

  # State 0 is certain throughout, so column 1 only ever decays.
  defp run(n) do
    bundle = %{a: @a, b: %{stay: @b}, learning_enabled: true}
    start = %{bundle: bundle, obs_history: [[1.0, 0.0]], marginal_state_belief: [1.0, 0.0]}

    Enum.reduce(1..n, start, fn _, state ->
      state = Map.put(state, :last_action, :stay)
      {:ok, %{bundle: with_a}} = DirichletUpdateA.run(@params, %{state: state})

      {:ok, %{bundle: with_b}} =
        DirichletUpdateB.run(@params, %{state: %{state | bundle: with_a}})

      %{state | bundle: with_b}
    end).bundle
  end

  defp columns(m), do: Enum.zip_with(m, & &1)

  test "200 updates at decay 0.01 keep every A and B column a distribution" do
    bundle = run(200)

    for m <- [bundle.a, bundle.b.stay], col <- columns(m) do
      assert_in_delta Enum.sum(col), 1.0, 1.0e-9
    end
  end

  test "a state with no new evidence keeps its likelihood and transition" do
    bundle = run(200)

    for {learned, original} <- [{bundle.a, @a}, {bundle.b.stay, @b}] do
      [_, got] = columns(learned)
      [_, want] = columns(original)
      Enum.zip_with(got, want, &assert_in_delta(&1, &2, 1.0e-9))
    end
  end

  test "the log likelihood stays finite" do
    for x <- List.flatten(DiscreteTime.inference_log_a(run(200))) do
      assert x > -40.0 and x <= 0.0
    end
  end
end
