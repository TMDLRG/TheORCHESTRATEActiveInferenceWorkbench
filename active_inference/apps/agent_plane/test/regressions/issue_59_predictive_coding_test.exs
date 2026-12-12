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

  test "the oscillation recipe's stability bound is the Hessian's top eigenvalue" do
    # F = pi1/2 (y - mu1)^2 + pi2/2 (mu1 - mu2)^2 has Hessian [[pi1+pi2, -pi2], [-pi2, pi2]].
    lam = (1.0 + 2.0 + :math.sqrt(1.0 + 4.0)) / 2.0
    assert_in_delta lam, 2.618033988749895, 1.0e-12

    final = fn eta ->
      %{mus: mus} = PC.sweep(1.0, 0.0, 0.0, 1.0, 1.0, eta, 200)
      mus |> List.last() |> then(fn {m1, m2} -> abs(m1) + abs(m2) end)
    end

    assert final.(0.75) < 10.0
    assert final.(0.8) > 100.0

    recipe =
      File.read!(
        Path.join([
          __DIR__,
          "../../../workbench_web/priv/cookbook/predictive-coding-oscillation.json"
        ])
      )

    refute recipe =~ "L \\approx \\pi_1 + \\pi_2"
    assert recipe =~ "lambda_max"
  end
end
