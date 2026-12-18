defmodule AgentPlane.Actions.BeginEpisode do
  @moduledoc """
  JIDO action: the world was put back to its start, so the agent starts a new episode.

  What the agent believes about *where it is* belongs to one episode: it goes back to the
  prior D, with no last action, observations or plan. What it has *learned* (A, B and their
  Dirichlet counts) is kept. A two-level agent's upper state (`:upper`: its message and
  the tick of its last step) belongs to the episode too and is cleared, so the first
  tick of the new episode computes the message anew.

  The action draw is a function of the bundle's `:rng_seed` and the step (issue #6), so the
  seed moves on too, by a pure function of the old one. Otherwise an agent that learns
  nothing would repeat the same walk in every episode.

  Without this the agent began its next episode sure that it stood where the last one ended.
  The transition model allows no jump to the start, so it navigated from the wrong tile, and
  the learners credited its observations to the wrong states.
  """

  use Jido.Action,
    name: "begin_episode",
    description: "Return the state belief to D for a new episode; keep the learned model.",
    schema: []

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.Telemetry.Context
  alias Jido.Agent.StateOp

  @impl true
  def run(_params, context) do
    state = context.state
    # The B learner's memory of the last transition (issue #236).
    bundle =
      state.bundle
      |> Map.drop([:prev_marginal_state_belief, :prev_action])
      |> Map.update(:rng_seed, 1, &next_seed/1)

    beliefs =
      Context.with_agent_context(state, fn -> DiscreteTime.fresh_beliefs(bundle) end)

    {:ok,
     %{
       obs_history: [],
       t: -1,
       policy_posterior: [],
       last_action: nil,
       last_acted_t: -1,
       last_planned_t: -1,
       last_policy_best_idx: 0,
       last_policies: nil,
       last_f: [],
       last_f_exact: [],
       last_g: [],
       marginal_state_belief: bundle.d,
       prior_state_belief: [],
       prior_for_t: -1,
       best_policy_chain: []
     },
     [
       # Results are merged into the state, which cannot remove keys from a map.
       %StateOp.SetPath{path: [:bundle], value: bundle},
       %StateOp.SetPath{path: [:beliefs], value: beliefs},
       # A merge would keep the old map's keys; the upper state must be gone.
       %StateOp.SetPath{path: [:upper], value: nil}
     ]}
  end

  defp next_seed(seed), do: :erlang.phash2({:next_episode, seed}, 4_294_967_296)
end
