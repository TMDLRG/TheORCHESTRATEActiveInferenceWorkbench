defmodule AgentPlane.Regressions.Issue51Test do
  @moduledoc """
  #51: ExactInference multiplied raw probabilities, so valid long sequences
  underflowed (evidence pinned at ln 1e-300 = -690.78, posterior uniform) and
  impossible sequences were indistinguishable from them.

  Reference: B = identity (the state never changes) and observations that are
  all o0, so the evidence has a closed form:

      p(y) = D0 * A00^T + D1 * A01^T
      ln p = ln D0 + T ln A00 + ln(1 + (D1/D0) (A01/A00)^T)
  """
  use ExUnit.Case, async: true

  alias AgentPlane.ExactInference

  @moduletag issue: [51]

  @a00 0.01
  @a01 0.005

  defp bundle do
    %{
      a: [[@a00, @a01], [1.0 - @a00, 1.0 - @a01]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      d: [0.5, 0.5]
    }
  end

  defp seq(t), do: {List.duplicate([1.0, 0.0], t), List.duplicate(:stay, t - 1)}

  defp truth(t),
    do: :math.log(0.5) + t * :math.log(@a00) + :math.log(1 + :math.pow(@a01 / @a00, t))

  test "short sequences are unchanged (regression guard)" do
    {obs, acts} = seq(5)
    assert_in_delta ExactInference.log_evidence(bundle(), obs, acts), truth(5), 1.0e-9
  end

  for t <- [120, 200, 1000] do
    test "T=#{t}: log evidence matches the closed form" do
      {obs, acts} = seq(unquote(t))
      got = ExactInference.log_evidence(bundle(), obs, acts)
      assert_in_delta got, truth(unquote(t)), 1.0e-6

      # Past ~T=150 this model's true value is below the old 1e-300 floor, so
      # the unscaled code reported exactly -690.7755 here.
      if truth(unquote(t)) < -700, do: assert(got < -690.7755, "pinned at the old floor")
    end
  end

  test "T=200: posterior is not uniform when the evidence is strongest" do
    {obs, acts} = seq(200)
    post = ExactInference.posterior_exact(bundle(), obs, acts)
    assert length(post) == 200

    # State 0 explains o0 twice as well per step: after 200 steps ~all mass.
    for q <- [hd(post), List.last(post)] do
      assert_in_delta Enum.at(q, 0), 1.0, 1.0e-9
      assert_in_delta Enum.sum(q), 1.0, 1.0e-12
    end
  end

  test "an impossible sequence is distinguishable from a long valid one" do
    impossible = %{
      a: [[1.0, 0.0], [0.0, 1.0]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      d: [1.0, 0.0]
    }

    # State 0 never changes and only emits o0, but o1 is observed at t=1.
    obs = [[1.0, 0.0], [0.0, 1.0]]
    assert ExactInference.log_evidence(impossible, obs, [:stay]) == :neg_infinity
  end
end
