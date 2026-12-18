defmodule WorkbenchWeb.L5Result do
  @moduledoc """
  The sentences that may be said about the L5 experiment, for every result
  (`docs/decisions/l5-two-level-model.md`, sections 4 and 6), and the texts a learner sees
  about L5 that depend on it.

  Used by the experiment harness (which prints the sentence chosen by first match) and by
  the example catalogue (which quotes the pass sentence with the recorded figures,
  `WorldModels.Spec.TwoLevelRelease.figures/0`).

  A share is a number from 0.0 to 1.0. Nothing here says "significant": W1 to W3 are
  thresholds set beforehand, and all three must pass.
  """

  alias WorldModels.Spec.TwoLevelRelease

  @typedoc "Shares of runs that reached the goal, per arm."
  @type figures :: %{h: float(), f0: float(), r: float(), fl: float(), fl1: float()}

  @typedoc "Which gates passed."
  @type gates :: %{w1: boolean(), w2: boolean(), w3: boolean()}

  @invalid "The test could not tell whether the upper level makes a difference."

  @doc "The sentence for an invalid experiment (a raise, or a failed T-certain or T-sum)."
  @spec invalid() :: String.t()
  def invalid, do: @invalid

  @doc """
  The sentence for a finished experiment, by first match in section 4's table: W1 fails;
  W1 passes and W2 fails; W1 and W2 pass and W3 fails; all pass.
  """
  @spec sentence(gates(), figures()) :: String.t()
  def sentence(%{w1: false}, f) do
    "The two-level agent reached the goal in #{pct(f.h)} of runs within 60 moves, below the 90% set beforehand."
  end

  def sentence(%{w1: true, w2: false}, f) do
    "With 3-move plans the agent reached the goal in #{pct(f.h)} of runs, and in #{pct(f.f0)} without the " <>
      "upper level: the upper level was not shown to raise that by the 30 points set beforehand."
  end

  def sentence(%{w1: true, w2: true, w3: false}, f) do
    "With the upper level the agent reached the goal more often (#{pct(f.h)} against #{pct(f.f0)}), but a " <>
      "random next region did nearly as well (#{pct(f.r)}): which region the upper level predicted was " <>
      "not shown to matter."
  end

  def sentence(%{w1: true, w2: true, w3: true}, f), do: pass(f)

  @doc "The sentence that may be said when W1, W2 and W3 all pass."
  @spec pass(figures()) :: String.t()
  def pass(f) do
    "On the 11x11 maze, within 60 moves, 200 runs: one agent whose model has two levels. The upper " <>
      "level covers regions of the maze: it scores plans over regions and predicts which region comes " <>
      "next. The lower level covers tiles: it takes that prediction as its preference for the region it " <>
      "will see next, and makes the moves. With the upper level, plans of 3 moves reached the goal in " <>
      "#{pct(f.h)} of runs; without it, #{pct(f.f0)}; with a random next region, #{pct(f.r)}."
  end

  @doc """
  The sentence that always goes with the result: what the flat agent did. The words "It
  reaches the goal too." are added only if the flat agent at temperature 1 meets W1's 90%.
  """
  @spec flat(figures()) :: String.t()
  def flat(f) do
    base =
      "A flat agent that looks 30 moves ahead reached the goal in #{pct(f.fl1)} of runs at the same " <>
        "temperature (today's example, at temperature 2: #{pct(f.fl)})."

    if f.fl1 >= 0.9, do: base <> " It reaches the goal too.", else: base
  end

  @doc "A share as a percentage: whole when it is whole, else with one decimal."
  @spec pct(number()) :: String.t()
  def pct(share) do
    tenths = round(share * 1000)

    if rem(tenths, 10) == 0,
      do: "#{div(tenths, 10)}%",
      else: "#{div(tenths, 10)}.#{rem(tenths, 10)}%"
  end

  @given "The region map is given, not learned."
  @pending "The experiment that measures this example has not been run yet, so no figures are shown " <>
             "(docs/decisions/l5-two-level-model.md, section 4)."

  @doc """
  The example catalogue's world note for the two-level L5 example: the pass sentence and
  the flat-agent sentence with the recorded figures, then "The region map is given, not
  learned." Before the figures are recorded it says that they are pending.
  """
  @spec world_note(figures() | nil) :: String.t()
  def world_note(figures \\ TwoLevelRelease.figures())

  def world_note(nil), do: "11×11 maze. " <> @pending <> " " <> @given

  def world_note(figures) do
    # The catalogue writes maze sizes with a multiplication sign.
    String.replace(pass(figures), "11x11", "11×11") <> " " <> flat(figures) <> " " <> @given
  end
end
