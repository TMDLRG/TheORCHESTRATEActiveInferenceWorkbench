defmodule AgentPlane.Regressions.Issue59Test do
  @moduledoc "#59: PredictiveCodingPass inferred its prior, so the precision-weighted equilibrium was unreachable."
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.PredictiveCodingPass, as: PC

  @moduletag issue: [59]

  test "prior mode converges to the precision-weighted equilibrium (y=1, mu2=-1, pi1=.5, pi2=5)" do
    %{mus: mus} = PC.sweep(1.0, 0.0, -1.0, 0.5, 5.0, 0.1, 400, true)
    {mu1, mu2} = List.last(mus)
    assert_in_delta mu2, -1.0, 1.0e-12
    assert_in_delta mu1, (0.5 * 1.0 + 5.0 * -1.0) / 5.5, 1.0e-6
  end

  test "default joint-inference mode is unchanged (mu2 moves)" do
    %{mus: mus} = PC.sweep(1.0, 0.0, -1.0, 0.5, 5.0, 0.05, 400)
    {_mu1, mu2} = List.last(mus)
    assert mu2 > -0.5
  end
end
