Code.require_file("../../support/l5_recompute_trace.exs", __DIR__)

defmodule WorkbenchWeb.L5.TwoLevelExperimentTest do
  @moduledoc """
  The L5 experiment of `docs/decisions/l5-two-level-model.md`, section 4, fixed before any
  multi-step run of the two-level agent.

  ## Running it

  Tagged `:slow_experiment` (excluded by default). The scale comes from
  `L5_EXPERIMENT_SCALE`:

    * unset or `smoke` — scripted walkers (`WorkbenchWeb.L5Walkers`) stand in for the
      agent in every arm. The whole pipeline runs (parallel runs, checks, trace,
      recomputation, freeze receipt, report); no verdict is given. This is the only way
      the harness is debugged before the freeze.
    * `full` — the experiment: on `hierarchical_maze` arms H (seeds 2001 to 2200), F0 and
      R (2001 to 2060), FL and FL1 (2001 to 2100); on `forked_paths` and
      `deceptive_dead_end` arms H, F0 and R (2001 to 2050). Only this scale prints the
      gates and the sentence. It is run once, after the freeze:

          L5_EXPERIMENT_SCALE=full mix test --only slow_experiment \\
            apps/workbench_web/test/integration/l5/two_level_experiment_test.exs

  `L5_EXPERIMENT_WORKERS` sets how many runs go in parallel (default 13);
  `L5_EXPERIMENT_OUT` the directory for the trace, the receipts and the report (default
  `docs/decisions/evidence/l5/experiment-<scale>-<UTC time>`).

  ## What it does

  Prints and writes the freeze receipt, runs every run in parallel over runs only,
  checks T-certain and T-sum on every upper step of every run, and aborts everything on
  the first raise or failed check (the experiment is then invalid: no verdict). Nothing
  but a count of finished runs is printed until all runs have finished. Then it writes
  the trace (one JSON row per step), asserts that arm H's bundle is the compiled L5
  example and that H, F0 and R differ only in the planner's `:message`, recomputes the
  figures from the trace alone (`test/support/l5_recompute_trace.exs`), prints the report, and prints the
  receipt again: it fails if any frozen file changed during the run.
  """
  use ExUnit.Case, async: false

  alias WorkbenchWeb.{L5Experiment, L5Result}

  @moduletag :slow_experiment
  @moduletag timeout: :infinity

  defp scale do
    case System.get_env("L5_EXPERIMENT_SCALE") do
      "full" -> :full
      _ -> :smoke
    end
  end

  defp out_dir(scale) do
    stamp = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(:basic)

    System.get_env("L5_EXPERIMENT_OUT") ||
      Path.join([
        L5Experiment.repo_root(),
        "active_inference/docs/decisions/evidence/l5",
        "experiment-#{scale}-#{stamp}"
      ])
  end

  test "the L5 experiment (section 4)" do
    scale = scale()
    out = out_dir(scale)
    File.mkdir_p!(out)
    root = L5Experiment.repo_root()
    workers = String.to_integer(System.get_env("L5_EXPERIMENT_WORKERS") || "13")

    before = L5Experiment.receipt(root)
    File.write!(Path.join(out, "receipt_start.txt"), L5Experiment.receipt_text(before))
    IO.puts("\n== L5 experiment, scale #{scale}: freeze receipt at the start ==")
    IO.puts(L5Experiment.receipt_text(before))

    runs = L5Experiment.plan(scale)
    prepared = if scale == :full, do: L5Experiment.prepare(Enum.uniq(Enum.map(runs, & &1.maze)))
    started = System.monotonic_time(:millisecond)

    progress = fn done, total ->
      if rem(done, 25) == 0 or done == total, do: IO.puts("runs finished: #{done} of #{total}")
    end

    outcome =
      L5Experiment.execute(runs, L5Experiment.runner(scale, prepared),
        workers: workers,
        progress: progress
      )

    wall_s = (System.monotonic_time(:millisecond) - started) / 1000

    case outcome do
      {:invalid, run, cause} ->
        File.write!(
          Path.join(out, "invalid.txt"),
          "The experiment is invalid: no verdict.\nrun: #{inspect(run)}\ncause:\n#{cause}\n"
        )

        IO.puts("INVALID after #{wall_s} s at #{inspect(run)}:\n#{cause}")
        IO.puts("SENTENCE: " <> L5Result.invalid())

        flunk(
          "the experiment is invalid (see #{Path.join(out, "invalid.txt")}); rerun with the same seeds once the cause is fixed"
        )

      {:ok, results} ->
        if scale == :full, do: :ok = L5Experiment.assert_arms_share!(results, prepared)

        trace = Path.join(out, "trace.jsonl")
        trace_hash = L5Experiment.write_trace!(results, trace)
        summary = L5Experiment.summarise(results)

        # The figures again, from the trace alone, by code that shares nothing with the
        # harness.
        again = L5Recompute.recompute(trace)

        for {{maze, arm}, s} <- summary do
          theirs = Map.fetch!(again["arms"], "#{maze}/#{arm}")
          assert theirs["runs"] == s.runs

          assert theirs["reached"] == s.reached,
                 "#{maze} #{arm}: the recomputation disagrees on success"

          assert theirs["upper_steps_counted"] == s.upper_steps_counted
          assert theirs["upper_steps_succeeded"] == s.upper_steps_succeeded
          assert theirs["moves_total"] == round(s.mean_moves_with_60s * s.runs)
        end

        gates = L5Experiment.gates(summary)
        assert again["gates"] == %{"W1" => gates.w1, "W2" => gates.w2, "W3" => gates.w3}

        later = L5Experiment.receipt(root)
        changes = L5Experiment.receipt_changes(before, later, [Path.basename(out), "evidence/l5"])

        lines =
          [
            "== L5 experiment, scale #{scale} ==",
            "runs: #{length(results)}, rows: #{again["rows"]}, workers: #{workers}, wall time: #{wall_s} s",
            "Elixir #{System.version()}, OTP #{System.otp_release()}, schedulers online #{System.schedulers_online()}",
            "trace: #{trace}",
            "trace SHA-256: #{trace_hash}",
            "the recomputation from the trace alone agrees on success, moves, upper steps and W1 to W3"
          ] ++ L5Experiment.report(summary, scale)

        File.write!(Path.join(out, "report.txt"), Enum.join(lines, "\n") <> "\n")
        File.write!(Path.join(out, "receipt_end.txt"), L5Experiment.receipt_text(later))

        IO.puts(Enum.join(lines, "\n"))
        IO.puts("\n== freeze receipt at the end ==")
        IO.puts(L5Experiment.receipt_text(later))

        assert changes == [], "the frozen state changed during the run: #{inspect(changes)}"
    end
  end
end
