defmodule WorkbenchWeb.Regressions.L5TwoLevelFiguresTest do
  @moduledoc """
  The figures a learner reads about the two-level L5 example are the ones the experiment
  measured (`docs/decisions/l5-two-level-model.md`, section 8.5).

  The experiment's report is kept as evidence
  (`docs/decisions/evidence/l5/experiment_report.txt`). These tests read the counts out of
  that report and hold `WorldModels.Spec.TwoLevelRelease.figures/0`, the sentence on the
  example's page and the switch itself to them, so a figure cannot be edited on one side
  alone. Nothing here runs an agent.
  """
  use ExUnit.Case, async: true

  alias WorkbenchWeb.GuideLive.ExampleCatalog
  alias WorkbenchWeb.L5Result
  alias WorldModels.Spec.TwoLevelRelease

  @evidence Path.expand("../../../../docs/decisions/evidence/l5", __DIR__)

  # At :design_only no figures are shown, so there is nothing to hold them to; the tests
  # are then skipped (and reported as skipped), not silently passed.
  @two_level_only if TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp report, do: File.read!(Path.join(@evidence, "experiment_report.txt"))

  defp lines(text), do: String.split(text, ~r/\r?\n/, trim: true)

  # "hierarchical_maze H: reached 200 of 200 (100%, ..." -> {200, 200}
  defp reached(text, arm) do
    [_, reached, runs] =
      Regex.run(~r/^hierarchical_maze #{arm}: reached (\d+) of (\d+) /m, text)

    {String.to_integer(reached), String.to_integer(runs)}
  end

  defp line_after(text, prefix) do
    text |> lines() |> Enum.find(&String.starts_with?(&1, prefix)) |> String.trim_leading(prefix)
  end

  @tag skip: @two_level_only
  test "the recorded figures are the report's counts, arm by arm" do
    text = report()
    figures = TwoLevelRelease.figures()

    assert is_map(figures), "the experiment has run; its figures must be recorded"

    for {key, arm, seeds} <- [
          {:h, "H", 200},
          {:f0, "F0", 60},
          {:r, "R", 60},
          {:fl, "FL", 100},
          {:fl1, "FL1", 100}
        ] do
      {reached, runs} = reached(text, arm)
      assert runs == seeds, "arm #{arm} ran #{runs} seeds, section 4 fixes #{seeds}"
      assert figures[key] == reached / runs, "arm #{arm}: #{reached} of #{runs} in the report"
    end
  end

  @tag skip: @two_level_only
  test "the gates hold on those counts, and the report says so" do
    text = report()
    {h, h_runs} = reached(text, "H")
    {f0, f0_runs} = reached(text, "F0")
    {r, r_runs} = reached(text, "R")

    # W1: 180 of 200 or more. W2 and W3: a difference of 0.30 or more.
    assert h_runs == 200 and h >= 180
    assert h / h_runs - f0 / f0_runs >= 0.30
    assert h / h_runs - r / r_runs >= 0.30

    for gate <- ["W1", "W2", "W3"] do
      assert Enum.any?(lines(text), &(&1 =~ ~r/^#{gate} \(.*\): PASS$/)), "#{gate} in the report"
    end

    assert text =~
             "the recomputation from the trace alone agrees on success, moves, upper steps and W1 to W3"

    assert TwoLevelRelease.mode() == :two_level
  end

  @tag skip: @two_level_only
  test "the page quotes the sentence the experiment printed, unedited" do
    text = report()
    figures = TwoLevelRelease.figures()

    assert line_after(text, "SENTENCE: ") == L5Result.pass(figures)
    assert line_after(text, "ALWAYS WITH: ") == L5Result.flat(figures)

    note = ExampleCatalog.fetch("l5-hierarchical-composition").world_note

    assert note ==
             String.replace(L5Result.pass(figures), "11x11", "11×11") <>
               " " <> L5Result.flat(figures) <> " The region map is given, not learned."

    assert note =~
             "reached the goal in 100% of runs; without it, 1.7%; with a random next region, 3.3%."

    assert note =~
             "A flat agent that looks 30 moves ahead reached the goal in 100% of runs at the same temperature (today's example, at temperature 2: 100%). It reaches the goal too."

    refute note =~ "has not been run yet"
  end

  test "the frozen files were the same at the end of the run as at its start" do
    [start_time | start_rest] = lines(File.read!(Path.join(@evidence, "receipt_start.txt")))
    [end_time | end_rest] = lines(File.read!(Path.join(@evidence, "receipt_end.txt")))

    assert start_time =~ ~r/^UTC time: 2026-12-18T/
    assert end_time =~ ~r/^UTC time: 2026-12-18T/
    assert start_time < end_time
    assert start_rest == end_rest
    assert Enum.any?(start_rest, &(&1 == "(clean)"))
    assert Enum.count(start_rest, &(&1 =~ ~r/^[0-9A-F]{64}  active_inference\//)) == 31
  end
end
