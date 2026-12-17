defmodule AgentPlane.Regressions.Issue141ActionsInProcessTest do
  @moduledoc """
  #141 leftover: a Complex or Resonant bird on the 8x8 meadow took seconds per action
  through `cmd/2`, against about half a second when the action was called directly.
  `Jido.Exec` ran every action in a separate task, copying the whole agent state
  (about 138 MB for those birds) to it and the result back. `AgentPlane.HaltOnError`
  now runs instructions in the calling process unless they set their own `:timeout`.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias SharedContracts.Blanket

  @moduletag issue: 141

  defmodule WhereAmI do
    @moduledoc false
    use Jido.Action, name: "where_am_i", schema: []
    def run(_params, _context), do: {:ok, %{ran_in: self()}}
  end

  defp agent do
    bundle =
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: Blanket.maze_default(),
        horizon: 1,
        policy_depth: 1
      )

    ActiveInferenceAgent.fresh("a141", bundle, Blanket.maze_default())
  end

  test "cmd/2 runs an action in the calling process, so the agent state is not copied" do
    {agent, _directives} = ActiveInferenceAgent.cmd(agent(), WhereAmI)
    assert agent.state.ran_in == self()
  end

  test "an instruction with its own timeout still gets one" do
    {agent, _directives} =
      ActiveInferenceAgent.cmd(agent(), %Jido.Instruction{
        action: WhereAmI,
        opts: [timeout: 5_000]
      })

    assert is_pid(agent.state.ran_in)
    refute agent.state.ran_in == self()
  end
end
