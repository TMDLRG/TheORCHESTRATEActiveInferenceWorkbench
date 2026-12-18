defmodule AgentPlane.ActiveInferenceAgent do
  @moduledoc """
  Native JIDO agent implementing discrete-time Active Inference (POMDP).

  This module uses the actual `Jido.Agent` behaviour from the JIDO library
  checked out in the umbrella's parent worktree. It is *not* a custom
  GenServer wearing a JIDO label.

  ## State schema

  The agent state carries every quantity the inference loop needs:

    * `:agent_id` — string, stable identifier.
    * `:bundle` — map, generative-model bundle (see `AgentPlane.BundleBuilder`).
    * `:blanket` — `SharedContracts.Blanket.t()` — the configured blanket.
    * `:beliefs` — `%{policy_index => belief()}` — state beliefs under each
       policy, belief being a list of categorical vectors, one per τ.
    * `:obs_history` — list of categorical observation vectors observed so far.
    * `:t` — integer time-step of the next observation to be processed.
    * `:policy_posterior` — current π (vector), recomputed every step.
    * `:last_action` — last atom emitted, or `nil`.
    * `:telemetry` — list of per-step telemetry maps (most recent first).
    * `:goal_idx` — 0-based index the agent considers the goal (for UI).
    * `:upper` — the upper level's state of a two-level agent
      (`AgentPlane.Actions.HierarchicalPlan`): its message and when it last stepped.
      `nil` for every other agent, in a new agent, and after a reset or a new episode.

  ## Actions

  Three JIDO actions drive the loop:

    * `AgentPlane.Actions.Perceive` — sweeps state beliefs (eq. 4.13 / B.5).
    * `AgentPlane.Actions.Plan` — computes F, G, π (eq. 4.14 / B.9).
      A two-level bundle (`AgentPlane.BundleBuilder.TwoLevel`) plans with
      `AgentPlane.Actions.HierarchicalPlan` instead, which runs the upper level's
      step and then this same `Plan`.
    * `AgentPlane.Actions.Act` — selects action, returns `Directive.Emit`
      for the `SharedContracts.ActionPacket` signal.

  Under JIDO's `cmd/2` contract, a full tick is
  `cmd(agent, [{Perceive, %{observation: obs}}, Plan, Act])`. `Perceive` REQUIRES
  an observation. The convenience `Step` action takes it and runs the same sequence.

  A tick that fails emits no action (issue #107):

    * `cmd/2` stops at the first action that fails (`AgentPlane.HaltOnError`), so the bare
      list `[Perceive, Plan, Act]` returns one `Error` directive and nothing else;
    * `Step` fails as a whole;
    * `Act` emits at most once per observation, so it also refuses when the actions are
      sent one by one and the failure of `Perceive` was overlooked.
  """

  use Jido.Agent,
    name: "active_inference_agent",
    description: "Discrete-time Active Inference POMDP agent (Parr, Pezzulo, Friston 2022)",
    category: "inference",
    tags: ["active-inference", "pomdp", "maze"],
    strategy: AgentPlane.HaltOnError,
    schema: [
      agent_id: [type: :string, default: "active-inference-agent"],
      bundle: [type: :map, default: %{}],
      blanket: [type: :any, default: nil],
      beliefs: [type: :map, default: %{}],
      obs_history: [type: {:list, :any}, default: []],
      t: [type: :integer, default: -1],
      policy_posterior: [type: {:list, :float}, default: []],
      last_action: [type: :atom, default: nil],
      # Issue #107: the t `Act` last emitted for; it emits once per observation.
      last_acted_t: [type: :integer, default: -1],
      # Issue #107: the t the last plan (`last_action`) was made for; `Act` emits only a
      # plan made for the current observation.
      last_planned_t: [type: :integer, default: -1],
      last_policy_best_idx: [type: :integer, default: 0],
      # The policy list `last_policy_best_idx` / `policy_posterior` refer to
      # when SophisticatedPlan re-enumerated it (nil: use `bundle.policies`).
      last_policies: [type: :any, default: nil],
      last_f: [type: {:list, :float}, default: []],
      # Issue #50: F with exact logs, report-only (>= -ln p(o)); `last_f` scores policies.
      last_f_exact: [type: {:list, :float}, default: []],
      # Issue #146: Perceive's mean-field sweep stamp (%{t, passes, converged?, fingerprint}).
      inference_stamp: [type: :any, default: nil],
      last_g: [type: {:list, :float}, default: []],
      marginal_state_belief: [type: {:list, :float}, default: []],
      # Issue #150: tau = 0 prior Perceive used this tick (and the t it is for).
      prior_state_belief: [type: {:list, :float}, default: []],
      prior_for_t: [type: :integer, default: -1],
      # Phase L — belief chain of the winning policy, for the trajectory overlay.
      best_policy_chain: [type: {:list, :any}, default: []],
      goal_idx: [type: :integer, default: 0],
      # The upper level's state of a two-level agent (HierarchicalPlan); nil otherwise.
      upper: [type: :any, default: nil],
      # Issue #84: run id of the last observation (provenance for equation spans).
      world_run_id: [type: {:or, [:string, nil]}, default: nil],
      telemetry: [type: {:list, :any}, default: []],

      # Plan §7.1 / §10.3 — provenance fields copied from the bundle at fresh/4.
      # Glass Engine resolves these to equation + family records at render time.
      spec_id: [type: {:or, [:string, nil]}, default: nil],
      bundle_id: [type: {:or, [:string, nil]}, default: nil],
      family_id: [type: {:or, [:string, nil]}, default: nil],
      primary_equation_ids: [type: {:list, :string}, default: []],
      verification_status: [type: :atom, default: :unverified]
    ]

  @doc """
  Create a fresh agent initialised for a given bundle and blanket.

  This helper sits atop the JIDO-provided `new/1` and pre-populates the
  belief tensor via `ActiveInferenceCore.DiscreteTime.fresh_beliefs/1` so
  the very first `Perceive` call has something to update.
  """
  @spec fresh(String.t(), map(), SharedContracts.Blanket.t(), keyword()) :: struct()
  def fresh(agent_id, bundle, blanket, opts \\ []) do
    # Issue #18/#28/#49: reject a structurally invalid bundle here, with a clear
    # error, instead of a BadMapError / silent truncation deep inside inference.
    :ok = AgentPlane.BundleValidator.validate_runnable!(bundle)

    # Issue #236: a fresh agent starts a new episode, so the previous episode's B-learning
    # memory (last marginal / action) must not survive in the bundle, or the first update
    # would credit a transition that never happened.
    bundle = Map.drop(bundle, [:prev_marginal_state_belief, :prev_action])

    goal_idx = Keyword.get(opts, :goal_idx, 0)

    # Plan §8.4 — fresh_beliefs drives `rollout_forward` for every policy,
    # so the spans deserve provenance. The agent doesn't exist yet in the
    # Jido sense, but all provenance keys are already on the bundle.
    beliefs =
      AgentPlane.Telemetry.Context.with_agent_context(
        %{
          agent_id: agent_id,
          spec_id: Map.get(bundle, :spec_id),
          bundle_id: Map.get(bundle, :bundle_id),
          family_id: Map.get(bundle, :family_id),
          verification_status: Map.get(bundle, :verification_status)
        },
        fn -> ActiveInferenceCore.DiscreteTime.fresh_beliefs(bundle) end
      )

    new(
      id: agent_id,
      state: %{
        agent_id: agent_id,
        bundle: bundle,
        blanket: blanket,
        beliefs: beliefs,
        obs_history: [],
        t: -1,
        policy_posterior: [],
        last_action: nil,
        last_policy_best_idx: 0,
        last_f: [],
        last_f_exact: [],
        inference_stamp: nil,
        last_g: [],
        marginal_state_belief: bundle.d,
        best_policy_chain: [],
        goal_idx: goal_idx,
        upper: nil,
        telemetry: [],

        # Plan §7.1 provenance — copy foreign keys from bundle so Glass
        # Engine can follow signal → agent_id → bundle_id → family_id → equation_ids.
        spec_id: Map.get(bundle, :spec_id),
        bundle_id: Map.get(bundle, :bundle_id),
        family_id: Map.get(bundle, :family_id),
        primary_equation_ids: Map.get(bundle, :primary_equation_ids, []),
        verification_status: Map.get(bundle, :verification_status, :unverified)
      }
    )
  end

  @doc """
  Run `actions` in order like `cmd/2` with a list and say whether all of them succeeded.

  Returns `{agent, directives, :ok}` or `{agent, directives, {:halted, error_directive}}`
  where `agent` is the state before the failing action. `Step` and the pure-mode episode
  runners use it, so that a failed action ends the tick (issue #107).
  """
  @spec run_chain(struct(), [module() | {module(), map()}]) ::
          {struct(), list(), :ok | {:halted, term()}}
  def run_chain(agent, actions) when is_list(actions) do
    Enum.reduce_while(actions, {agent, [], :ok}, fn action, {ag, dirs, :ok} ->
      {next, new_dirs} = cmd(ag, action)
      new_dirs = List.wrap(new_dirs)

      case Enum.find(new_dirs, &match?(%Jido.Agent.Directive.Error{}, &1)) do
        nil -> {:cont, {next, dirs ++ new_dirs, :ok}}
        err -> {:halt, {ag, dirs ++ new_dirs, {:halted, err}}}
      end
    end)
  end

  # Plan §12 Phase 3 — route signals driven by `AgentPlane.Runtime` onto
  # the three Active Inference actions. Unmatched signals fall through to
  # Jido's default `{signal.type, signal.data}` behavior.
  @doc false
  def signal_routes(_ctx) do
    [
      {"active_inference.perceive", AgentPlane.Actions.Perceive},
      {"active_inference.plan", AgentPlane.Actions.Plan},
      {"active_inference.sophisticated_plan", AgentPlane.Actions.SophisticatedPlan},
      {"active_inference.hierarchical_plan", AgentPlane.Actions.HierarchicalPlan},
      {"active_inference.act", AgentPlane.Actions.Act},
      {"active_inference.dirichlet_update_a", AgentPlane.Actions.DirichletUpdateA},
      {"active_inference.dirichlet_update_b", AgentPlane.Actions.DirichletUpdateB},
      {"active_inference.step", AgentPlane.Actions.Step},
      {"active_inference.begin_episode", AgentPlane.Actions.BeginEpisode}
    ]
  end
end
