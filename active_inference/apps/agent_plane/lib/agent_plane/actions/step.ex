defmodule AgentPlane.Actions.Step do
  @moduledoc """
  Convenience JIDO action: run the full Perceive → Plan → Act sequence in
  one `cmd/2` call.

  This is purely sugar — internally it delegates to the three canonical
  actions via the agent's own `cmd/2`. We do not re-implement the math.
  A two-level bundle (`AgentPlane.BundleBuilder.TwoLevel`) is planned with
  `AgentPlane.Actions.HierarchicalPlan` in place of `Plan`.

  When one of the three fails, the whole step fails: no action is emitted and the
  agent stays as it was (issue #107).

  When the bundle sets `:learning_enabled` (default `false`), a Dirichlet
  update to the A likelihood (`DirichletUpdateA`, eq. 7.10) runs *after* the
  Perceive→Plan→Act tick, so the model the agent planned and acted with this
  step is the one in force, and learning updates it for the next step. The
  posterior `q(s)` it conditions on is the one Plan just computed. A learner that
  fails is reported as an `Error` directive beside the action, which was chosen
  before it ran. For every
  bundle that leaves learning off this is a strict no-op — `/labs` is
  unaffected.
  """

  use Jido.Action,
    name: "step",
    description: "Run one full perception–planning–action tick.",
    schema: [
      observation: [type: :any, required: true],
      dispatch: [type: :any, default: nil]
    ]

  alias AgentPlane.Actions.{
    Act,
    DirichletUpdateA,
    DirichletUpdateB,
    HierarchicalPlan,
    Perceive,
    Plan
  }

  alias AgentPlane.BundleBuilder.TwoLevel

  @impl true
  def run(%{observation: obs, dispatch: dispatch}, context) do
    # JIDO 2 records the subclass in `:agent_module`; the parent `__struct__`
    # is `Jido.Agent`, which has no `cmd/2`. Dispatch through the subclass so
    # the nested Perceive→Plan→Act→learn calls resolve.
    agent_module = context.agent.agent_module || context.agent.__struct__

    # The planner follows the bundle: a two-level model plans with HierarchicalPlan.
    planner = if TwoLevel.two_level?(context.state.bundle), do: HierarchicalPlan, else: Plan
    tick = [{Perceive, %{observation: obs}}, planner, {Act, %{dispatch: dispatch}}]

    case agent_module.run_chain(context.agent, tick) do
      {acted, directives, :ok} ->
        {learned, learner_directives, _status} =
          agent_module.run_chain(acted, learners(acted.state.bundle))

        {:ok, Map.drop(learned.state, [:agent_module, :__struct__]),
         directives ++ learner_directives}

      {_agent, _directives, {:halted, %{error: error}}} ->
        {:error, error}
    end
  end

  # Online model learning, gated on the bundle flag. Issue #8: B learning is part of
  # the canonical tick too (A first, then the transition B credited to the previous
  # tick's action).
  defp learners(%{learning_enabled: true}), do: [DirichletUpdateA, DirichletUpdateB]
  defp learners(_bundle), do: []
end
