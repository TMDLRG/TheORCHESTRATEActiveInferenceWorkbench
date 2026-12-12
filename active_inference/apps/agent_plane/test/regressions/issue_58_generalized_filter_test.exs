defmodule AgentPlane.Regressions.Issue58Test do
  @moduledoc "Regression for #58: the filter needs the derivative data term, and big precision steps must stay finite."
  use ExUnit.Case, async: true

  alias AgentPlane.Skills.GeneralizedFilter, as: GF

  @moduletag issue: [58]

  defp run_traj(opts), do: GF.trajectory(fn t -> 3.0 * :math.sin(3.0 * t) / 3.0 end, opts)

  test "pi_f changes v when dy is available" do
    final_v = fn pi_f ->
      run_traj(steps: 120, pi_s: 20.0, pi_f: pi_f, dt: 0.05) |> List.last() |> Map.fetch!(:v)
    end

    vs = Enum.map([0.5, 1.0, 5.0, 100.0], final_v)
    assert vs |> Enum.uniq() |> length() > 1, "v must depend on pi_f: #{inspect(vs)}"
    assert Enum.any?(vs, &(abs(&1) > 1.0e-6)), "v must not stay at 0: #{inspect(vs)}"
  end

  test "pi_s=100 with dt=0.05 over 300 steps stays finite" do
    traj = run_traj(steps: 300, pi_s: 100.0, pi_f: 1.0, dt: 0.05)

    mse =
      traj
      |> Enum.map(fn p -> (p.x - p.y) * (p.x - p.y) end)
      |> then(&(Enum.sum(&1) / length(&1)))

    assert mse < 1.0, "mse #{mse}"
    assert Enum.all?(traj, &(abs(&1.x) < 10.0 and abs(&1.v) < 100.0))
  end

  test "no dy: previous behaviour" do
    {:ok, r} =
      GF.run(
        %{y: 1.0, x: 0.0, v: 0.0, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, dt: 0.1, f_prior: 0.0},
        %{}
      )

    assert r.v == 0.0
    assert r.x > 0.0
  end
end
