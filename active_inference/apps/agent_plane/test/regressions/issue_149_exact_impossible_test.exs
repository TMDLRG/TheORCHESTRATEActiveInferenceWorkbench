defmodule AgentPlane.Regressions.Issue149Test do
  @moduledoc """
  #149: `posterior_exact/3` normalised an all-zero alpha to a UNIFORM vector, so an
  impossible observation sequence returned a plausible posterior (and a finite
  free energy) while `log_evidence/4` correctly said `:neg_infinity`.
  `Math.kl_checked/2` (and `dot`/`hadamard`) silently truncated to the shorter
  vector, producing e.g. a negative KL.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.ExactInference, as: EI

  @moduletag issue: [149]

  defp bundle,
    do: %{a: [[1.0, 0.0], [0.0, 1.0]], b: %{stay: [[1.0, 0.0], [0.0, 1.0]]}, d: [1.0, 0.0]}

  test "impossible observation: evidence -inf, posterior all-zero, free energy infinite" do
    obs = [[0.0, 1.0]]
    assert EI.log_evidence(bundle(), obs, []) == :neg_infinity
    assert EI.posterior_exact(bundle(), obs, []) == [[0.0, 0.0]]
    assert EI.free_energy(bundle(), [[0.5, 0.5]], obs, []) == :infinity
  end

  test "impossible later step (3-step sequence) is also reported impossible" do
    obs = [[1.0, 0.0], [0.0, 1.0], [0.0, 1.0]]
    actions = [:stay, :stay]
    assert EI.log_evidence(bundle(), obs, actions) == :neg_infinity
    assert EI.posterior_exact(bundle(), obs, actions) == List.duplicate([0.0, 0.0], 3)
    assert EI.free_energy(bundle(), List.duplicate([0.5, 0.5], 3), obs, actions) == :infinity
  end

  test "a possible sequence is unchanged" do
    obs = [[1.0, 0.0], [1.0, 0.0]]
    assert [[1.0, +0.0], [1.0, +0.0]] = EI.posterior_exact(bundle(), obs, [:stay])
    assert is_float(EI.free_energy(bundle(), [[1.0, 0.0], [1.0, 0.0]], obs, [:stay]))
  end

  test "kl_checked / dot / hadamard reject mismatched lengths" do
    assert_raise ArgumentError, fn -> M.kl_checked([0.5, 0.5], [1.0]) end
    assert_raise ArgumentError, fn -> M.kl_checked([1.0], [0.5, 0.5]) end
    assert_raise ArgumentError, fn -> M.dot([1.0, 2.0], [1.0]) end
    assert_raise ArgumentError, fn -> M.hadamard([1.0], [1.0, 2.0]) end
    assert M.kl_checked([0.5, 0.5], [0.5, 0.5]) == 0.0
  end
end
