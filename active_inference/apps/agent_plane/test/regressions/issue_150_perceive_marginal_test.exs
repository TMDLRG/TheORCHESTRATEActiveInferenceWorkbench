defmodule AgentPlane.Regressions.Issue150Test do
  @moduledoc """
  #150: Perceive never advanced `marginal_state_belief`, so a perception-only
  (HMM, planner :none) run fed the stale initial D into every sweep and the
  belief froze after one tick; the UI heatmap showed the fixed prior.
  Perceive now publishes the current posterior as `marginal_state_belief`, and
  Plan/SophisticatedPlan keep using the SAME predictive prior Perceive used
  (`prior_state_belief`), so evidence is not double counted when a planner runs.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Actions.{Perceive, Plan}

  @moduletag issue: [150]

  defmodule Adapter do
    @moduledoc false
    def to_obs_vector(%{obs: v}), do: v
    def n_obs, do: 2
  end

  defp hmm do
    %{
      # weak evidence per tick
      a: [[0.6, 0.4], [0.4, 0.6]],
      b: %{stay: [[0.95, 0.05], [0.05, 0.95]]},
      c: [0.0, 0.0],
      d: [0.5, 0.5],
      e: [1.0],
      policies: [[:stay]],
      horizon: 1,
      obs_adapter: Adapter,
      action_selection: :argmax
    }
  end

  defp fresh(bundle) do
    %{
      bundle: bundle,
      beliefs: DT.fresh_beliefs(bundle),
      obs_history: [],
      marginal_state_belief: bundle.d,
      last_action: nil,
      policy_posterior: [],
      t: -1
    }
  end

  defp perceive(state, obs) do
    {:ok, params} = Perceive.validate_params(%{observation: %{obs: obs}})
    {:ok, out} = Perceive.run(params, %{state: state})
    Map.merge(state, out)
  end

  test "perception-only run: the marginal advances every tick and accumulates evidence" do
    {_, trace} =
      Enum.reduce(1..6, {fresh(hmm()), []}, fn _, {st, acc} ->
        st = perceive(st, [1.0, 0.0])
        {st, [hd(st.marginal_state_belief) | acc]}
      end)

    trace = Enum.reverse(trace)
    # strictly increasing: the posterior keeps sharpening instead of freezing
    assert trace |> Enum.chunk_every(2, 1, :discard) |> Enum.all?(fn [x, y] -> y > x end),
           inspect(trace)

    assert hd(trace) > 0.6
    assert List.last(trace) > 0.99
  end

  test "a planner tick does not double count: Plan sees the prior Perceive used" do
    st = fresh(hmm()) |> perceive([1.0, 0.0])
    {:ok, with_plan} = Plan.run(%{}, %{state: st})
    st_no_perceive_marginal = %{st | marginal_state_belief: hmm().d}
    {:ok, ref} = Plan.run(%{}, %{state: st_no_perceive_marginal})

    # Plan's resulting belief must not depend on Perceive having advanced the marginal.
    assert_in_delta hd(with_plan.marginal_state_belief), hd(ref.marginal_state_belief), 1.0e-9
  end
end
