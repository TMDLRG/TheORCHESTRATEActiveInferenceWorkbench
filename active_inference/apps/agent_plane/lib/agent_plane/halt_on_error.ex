defmodule AgentPlane.HaltOnError do
  @moduledoc """
  JIDO strategy: run the instructions of one `cmd/2` in order and stop at the first
  that fails (issue #107).

  `Jido.Agent.Strategy.Direct` reports a failed instruction as an `Error` directive and
  then runs the ones after it. For `[Perceive, Plan, Act]` that meant a tick whose
  observation was refused still planned and emitted a world action. Each instruction is
  still executed by `Direct`; only what happens after a failure differs.

  What succeeded before the failure is kept: its state and its directives.

  The failure is also left in the strategy state, so a caller that only gets the agent
  back (`Jido.AgentServer.call/3` answers `{:ok, agent}` either way) can ask for it with
  `strategy_snapshot/1`: `status: :failure`, with the error in `result`. The next
  successful `cmd/2` clears it.

  ## Actions run in the calling process (issue #141)

  `Jido.Exec` runs an action with a timeout in a separate task, and the action's
  context holds the whole agent state twice (`:state` and `:agent`). For a Complex or
  Resonant Meadow bird on the 8x8 meadow that state is about 138 MB of floats, so each
  action spent seconds copying it to the task and copying the result back. Instructions
  without their own `:timeout` therefore get `timeout: 0`, which `Jido.Exec` runs in
  the calling process. The actions are pure computations; a caller that needs a bound
  on the wait sets it on the call (`AgentPlane.Runtime` does, 28 s per signal), or
  gives the instruction an explicit `:timeout`.
  """

  use Jido.Agent.Strategy

  alias Jido.Agent.Directive
  alias Jido.Agent.Strategy.Direct
  alias Jido.Instruction
  alias Jido.Agent.Strategy.State, as: StrategyState

  @doc "Run `instructions` in order until one fails."
  @impl true
  def cmd(agent, instructions, ctx) when is_list(instructions) do
    {agent, directives, error} =
      Enum.reduce_while(instructions, {agent, [], nil}, fn instruction, {acc, directives, nil} ->
        {next, new} = Direct.cmd(acc, [in_process(instruction)], ctx)

        case Enum.find(new, &match?(%Directive.Error{}, &1)) do
          nil -> {:cont, {next, directives ++ new, nil}}
          %{error: error} -> {:halt, {next, directives ++ new, error}}
        end
      end)

    {record(agent, error), directives}
  end

  @doc "`:failure` with the error in `result` when the last `cmd/2` failed, else `:idle`."
  @impl true
  def snapshot(agent, _ctx), do: Jido.Agent.Strategy.default_snapshot(agent)

  @doc "Does nothing: every `cmd/2` runs to its end or to the first failure."
  @impl true
  def tick(agent, _ctx), do: {agent, []}

  @doc """
  What went wrong, for people. Jido wraps the cause in an error that only says
  "Instruction failed".
  """
  @spec explain(Exception.t()) :: String.t()
  def explain(%{details: %{reason: %{__exception__: true} = cause}}), do: explain(cause)
  def explain(error), do: Exception.message(error)

  defp in_process(%Instruction{opts: opts} = instruction),
    do: %{instruction | opts: Keyword.put_new(opts || [], :timeout, 0)}

  defp in_process(other), do: other

  defp record(agent, nil) do
    if StrategyState.status(agent) == :failure, do: StrategyState.clear(agent), else: agent
  end

  defp record(agent, error),
    do: StrategyState.put(agent, %{module: __MODULE__, status: :failure, result: error})
end
