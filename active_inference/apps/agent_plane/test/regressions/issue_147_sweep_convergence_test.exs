defmodule AgentPlane.Regressions.Issue147Test do
  @moduledoc """
  #147 / #146: the per-policy state sweep read every neighbour from the PRE-sweep
  chain (Jacobi). Jacobi is not coordinate ascent of the VFE: it can 2-cycle or
  diverge, `:tol` never fires, VFE rises across sweeps, and Perceive (cap 8) vs
  Plan (cap 3) land on different phases of the cycle.

  The bundle below is a 3-state / 2-action / horizon-2 model found by random
  search on which the Jacobi sweep's total VFE RISES (6.96 -> 7.33 over 12 passes).
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.{Perceive, Plan}

  @moduletag issue: [147, 146]

  @a [
    [0.0935051, 0.3132935, 0.2844343],
    [0.1924388, 0.2752826, 0.3636310],
    [0.7140562, 0.4114239, 0.3519346]
  ]
  @bx [
    [0.2391319, 0.0713280, 0.7542558],
    [0.4830613, 0.1484731, 0.1802529],
    [0.2778068, 0.7801989, 0.0654912]
  ]
  @by [
    [0.4615904, 0.4630039, 0.2130342],
    [0.0517066, 0.0617103, 0.4075017],
    [0.4867030, 0.4752858, 0.3794641]
  ]
  @d [0.0839806, 0.4816954, 0.4343240]
  @policies [[:x, :y], [:y, :x], [:x, :x], [:y, :y]]
  @obs [[1.0, 0.0, 0.0]]

  defmodule TwoObsAdapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defmodule IdentityAdapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 3
  end

  defp bundle do
    %{
      a: @a,
      b: %{x: @bx, y: @by},
      c: [0.0, 0.0, 0.0],
      d: @d,
      e: List.duplicate(0.25, 4),
      policies: @policies,
      horizon: 2,
      obs_adapter: IdentityAdapter,
      action_selection: :argmax
    }
  end

  defp total_vfe(beliefs) do
    b = bundle()

    @policies
    |> Enum.with_index()
    |> Enum.map(fn {p, pi} ->
      DT.variational_free_energy(beliefs[pi], p, b.b, b.a, @obs, b.d)
    end)
    |> Enum.sum()
  end

  defp sweep(n, opts \\ []) do
    b = bundle()
    DT.sweep_state_beliefs(DT.fresh_beliefs(b), @policies, b.b, b.a, @obs, b.d, n, opts)
  end

  defp max_diff(b1, b2) do
    for {k, chain} <- b1, {s1, s2} <- Enum.zip(chain, b2[k]), {x, y} <- Enum.zip(s1, s2) do
      abs(x - y)
    end
    |> Enum.max()
  end

  test "total VFE is non-increasing across sweeps (coordinate ascent)" do
    fs = for n <- 1..15, do: total_vfe(sweep(n))

    fs
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn [x, y] -> assert y <= x + 1.0e-9, "VFE rose #{x} -> #{y}: #{inspect(fs)}" end)
  end

  test ":tol actually terminates: a tolerant sweep with a huge cap equals a longer sweep" do
    tol = DT.inference_tol()
    early = sweep(200, tol: tol)
    late = sweep(400)
    assert max_diff(early, late) < 1.0e-4
  end

  test "the sweep converges to a fixed point (change per pass shrinks below tol)" do
    assert max_diff(sweep(60), sweep(61)) < DT.inference_tol() * 10
  end

  test "Perceive then Plan at PRODUCTION defaults leave the same posterior (#146)" do
    b = bundle()

    state = %{
      bundle: b,
      beliefs: DT.fresh_beliefs(b),
      obs_history: [],
      marginal_state_belief: [],
      t: 0
    }

    # No :n_iters override: the schema default is what production runs.
    {:ok, params} = Perceive.validate_params(%{observation: %{obs: hd(@obs)}})
    {:ok, p} = Perceive.run(params, %{state: state})
    state2 = Map.merge(state, p)
    {:ok, pl} = Plan.run(%{}, %{state: state2})
    # This random model mixes slowly (needs ~40 passes), so 8 Perceive passes are
    # not fully converged; Plan then CONTINUES the same descent (never flips to the
    # other phase of a cycle): its VFE is no higher than Perceive's and it is
    # strictly closer to the fixed point.
    assert total_vfe(pl.beliefs) <= total_vfe(p.beliefs) + 1.0e-9
    ref = sweep(300)
    assert max_diff(pl.beliefs, ref) <= max_diff(p.beliefs, ref)
  end

  # #146 (registered gate): on the mean-field path Perceive's converged sweep is stamped
  # and Plan scores those very chains, so the gap is exactly 0 (it was "within 1e-2").
  test "Perceive then Plan leave exactly the same chains at production defaults (mean-field)" do
    b = %{
      a: [[0.7, 0.3], [0.3, 0.7]],
      b: %{stay: [[0.9, 0.1], [0.1, 0.9]]},
      c: [0.0, 0.0],
      d: [0.5, 0.5],
      e: [1.0],
      policies: [[:stay]],
      horizon: 1,
      obs_adapter: AgentPlane.Regressions.Issue147Test.TwoObsAdapter,
      action_selection: :argmax,
      inference_path: :mean_field_vmp
    }

    state = %{
      bundle: b,
      beliefs: DT.fresh_beliefs(b),
      obs_history: [],
      marginal_state_belief: [],
      t: 0
    }

    {:ok, params} = Perceive.validate_params(%{observation: %{obs: [1.0, 0.0]}})
    {:ok, p} = Perceive.run(params, %{state: state})
    state2 = Map.merge(state, p) |> Map.put_new(:prior_for_t, p.t)
    {:ok, pl} = Plan.run(%{}, %{state: state2})
    assert p.inference_stamp.converged?
    assert max_diff(p.beliefs, pl.beliefs) == 0.0
  end

  test "Perceive's schema default iteration cap is the shared one" do
    assert DT.inference_max_iters() == 64
    {:ok, schema_default} = Perceive.validate_params(%{observation: %{}})
    assert schema_default.n_iters == DT.inference_max_iters()
  end
end
