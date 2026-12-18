defmodule AgentPlane.Regressions.Issue224BuilderRngSeedTest do
  @moduledoc """
  #224 — only `for_maze` forwarded `:rng_seed`; the other builders dropped it, so
  "seeded" runs of those bundles were all the same trajectory. Every builder must
  forward the seed (default 0) onto the bundle, where `DiscreteTime` reads it.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}
  alias SharedContracts.Blanket

  @moduletag issue: [224]

  @builders [
    maze: &__MODULE__.maze/1,
    birdsong: &Birdsong.build/1,
    cue_task: &CueTask.build/1,
    meadow_simple: &__MODULE__.meadow_simple/1,
    meadow_complex: &__MODULE__.meadow_complex/1,
    meadow_complex_position: &__MODULE__.meadow_complex_position/1,
    meadow_convergent: &__MODULE__.meadow_convergent/1,
    meadow_convergent_bearing: &__MODULE__.meadow_convergent_bearing/1,
    meadow_convergent_offset: &__MODULE__.meadow_convergent_offset/1,
    meadow_resonant: &__MODULE__.meadow_resonant/1,
    meadow_resonant_swap: &__MODULE__.meadow_resonant_swap/1
  ]

  @doc false
  def maze(o),
    do:
      BundleBuilder.for_maze(
        [
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: Blanket.maze_default()
        ] ++
          o
      )

  @doc false
  def meadow_simple(o), do: Meadow.simple([width: 4, height: 4, preferred_token: :t1] ++ o)
  @doc false
  def meadow_complex(o), do: Meadow.complex([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_complex_position(o),
    do: Meadow.complex_position([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_convergent(o),
    do: Meadow.convergent([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_convergent_bearing(o),
    do: Meadow.convergent_bearing([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_convergent_offset(o),
    do: Meadow.convergent_offset([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_resonant(o), do: Meadow.resonant([width: 4, height: 4, preferred_token: :t1] ++ o)

  @doc false
  def meadow_resonant_swap(o),
    do: Meadow.resonant_swap([width: 4, height: 4, preferred_token: :t1] ++ o)

  for {name, _} <- @builders do
    test "#{name}: forwards :rng_seed and defaults to 0" do
      build = Keyword.fetch!(@builders, unquote(name))
      assert build.(horizon: 1, policy_depth: 1, rng_seed: 7).rng_seed == 7
      assert build.(horizon: 1, policy_depth: 1).rng_seed == 0
    end
  end
end
