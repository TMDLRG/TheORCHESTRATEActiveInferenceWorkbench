# Timing of one step, docs/decisions/l5-two-level-model.md (ship-gate step 14).
#
#   MIX_ENV=test mix run docs/decisions/evidence/l5/timing.exs
#
# Times one whole tick (Perceive, the planner, Act, as Labs runs it) of the compiled L5
# example on `hierarchical_maze`, from the start tile: the prior D and the observation
# the start tile gives. It is one decision from a set belief, repeated; the agent is
# never stepped twice in a row and nothing about what it chose is printed, so this is
# not a look at the experiment.
#
# Two bundles: the two-level one (arms H, F0 and R) and the example without its upper
# block (arms FL and FL1: one level, `lookahead: 30`). One worker, then 13 at once.
#
# The projection is an upper bound: every run is taken to use all 60 moves, and the two
# smaller mazes are costed at the 11x11 maze's time per step.

alias AgentPlane.ActiveInferenceAgent
alias AgentPlane.Actions.{Act, HierarchicalPlan, Perceive, Plan}
alias AgentPlane.BundleBuilder.TwoLevel
alias WorkbenchWeb.SpecCompiler
alias WorldModels.Seeds
alias WorldPlane.{ObservationEncoder, Worlds}

maze = Worlds.fetch(:hierarchical_maze)
spec = Seeds.Examples.fetch("example-l5-hierarchical-composition")

# The same spec without its upper block and that block's wires (arms FL and FL1).
upper = for %{type: "meta_agent", id: id} <- spec.topology.nodes, do: id

flat_spec = %{
  spec
  | topology: %{
      spec.topology
      | nodes: Enum.reject(spec.topology.nodes, &(&1.id in upper)),
        edges: Enum.reject(spec.topology.edges, &(&1.from_node in upper or &1.to_node in upper))
    }
}

tick = fn agent, planner, packet ->
  {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: packet}})
  {a2, _} = ActiveInferenceAgent.cmd(a1, planner)
  {a3, _} = ActiveInferenceAgent.cmd(a2, Act)
  a3
end

IO.puts(
  "#{DateTime.utc_now() |> DateTime.truncate(:second)} UTC, elixir #{System.version()}, " <>
    "otp #{System.otp_release()}, schedulers #{System.schedulers_online()}"
)

# {name, spec, steps at most in the full plan}
#   two-level: (200 + 60 + 60) runs on the 11x11 maze and 2 x 3 x 50 on the small mazes, x 60
#   flat:      (100 + 100) runs, x 60
cases = [
  {"Two-level (arms H, F0, R)", spec, (320 + 300) * 60},
  {"One level, lookahead 30 (arms FL, FL1)", flat_spec, 200 * 60}
]

hours =
  for {name, which, steps} <- cases do
    {:ok, bundle, _opts} = SpecCompiler.compile(which, maze)
    {:ok, blanket} = SpecCompiler.agent_blanket(which, maze)
    planner = if TwoLevel.two_level?(bundle), do: HierarchicalPlan, else: Plan

    packet =
      ObservationEncoder.encode(
        %{maze: maze, pos: maze.start, t: 0, run_id: "timing", terminal?: false},
        blanket
      )

    agent = ActiveInferenceAgent.fresh("timing", bundle, blanket, goal_idx: SpecCompiler.goal_idx(maze))
    one = fn -> :timer.tc(fn -> tick.(agent, planner, packet) end) |> elem(0) end

    # One warm-up, then five alone.
    one.()
    alone = for _ <- 1..5, do: one.()

    together =
      1..13
      |> Task.async_stream(fn _ -> for(_ <- 1..3, do: one.()) end,
        max_concurrency: 13,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, times} -> times end)

    ms = fn us -> Float.round(us / 1000, 1) end
    mean13 = Enum.sum(together) / length(together)
    median1 = alone |> Enum.sort() |> Enum.at(2)
    h = steps * mean13 / 13 * 1.2 / 3.6e9

    IO.puts(
      "#{name}: #{bundle.dims.n_states} states, #{bundle.dims.n_obs} outcomes, " <>
        "#{length(bundle.policies)} plans, lookahead #{bundle.lookahead}, planner #{inspect(planner)}. " <>
        "One worker: median #{ms.(median1)} ms a tick (#{Enum.map_join(alone, ", ", &"#{ms.(&1)}")}). " <>
        "13 at once: mean #{ms.(mean13)} ms a tick; at most #{steps} steps at 13 workers, plus 20%: " <>
        "#{Float.round(h, 2)} h"
    )

    h
  end

IO.puts("Upper bound for the whole experiment: #{Float.round(Enum.sum(hours), 2)} h")
