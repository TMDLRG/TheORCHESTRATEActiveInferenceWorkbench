# Recompute the L5 experiment's figures from its trace alone.
#
#     elixir apps/workbench_web/test/support/l5_recompute_trace.exs <trace.jsonl>
#
# Section 4 of docs/decisions/l5-two-level-model.md: "A separate script recomputes
# success, moves, the upper-step success rate and W1 to W3 from the trace alone."
#
# This file uses nothing of the project: no module of the workbench is loaded, only
# Elixir's standard library (the JSON module, Elixir 1.18 or later). It reads one JSON
# object per line, one line per step, and prints what it finds as one JSON object. The
# harness compares that with its own figures; section 8 records agreement or where it
# fails.
#
# Definitions (the packet's):
#   * a run is the rows of one (maze, arm, seed), in step order;
#   * moves = the number of rows of the run (every applied action is a move, blocked or
#     not);
#   * reached = the last row of the run says the world was terminal after it, and the run
#     has at most 60 rows (the 60th counts);
#   * an upper step is a row with "upper_ran": true. Its named region is the largest
#     entry of its "m" (lowest index on ties). It succeeded if, at the next upper step of
#     the same run, the most probable region ("current_region") is the named one. The
#     last upper step of a run is not counted;
#   * W1: arm H reaches the goal in at least 180 of 200 runs on hierarchical_maze (in
#     general: at least 90% of its runs);
#   * W2: share(H) - share(F0) >= 0.30, W3: share(H) - share(R) >= 0.30, on
#     hierarchical_maze, decided in whole numbers so that exactly 0.30 passes.

defmodule L5Recompute do
  @moduledoc false

  @budget 60
  @main_maze "hierarchical_maze"

  def recompute(path) do
    runs =
      path
      |> File.stream!()
      |> Stream.map(&String.trim/1)
      |> Stream.reject(&(&1 == ""))
      |> Stream.map(&JSON.decode!/1)
      |> Enum.group_by(&{&1["maze"], &1["arm"], &1["seed"]})
      |> Map.new(fn {key, rows} -> {key, Enum.sort_by(rows, & &1["step"])} end)

    arms =
      runs
      |> Enum.group_by(fn {{maze, arm, _seed}, _rows} -> {maze, arm} end, fn {_key, rows} ->
        rows
      end)
      |> Map.new(fn {{maze, arm}, arm_runs} -> {"#{maze}/#{arm}", arm_summary(arm_runs)} end)

    %{
      "arms" => arms,
      "gates" => gates(arms),
      "rows" => runs |> Map.values() |> Enum.map(&length/1) |> Enum.sum()
    }
  end

  defp arm_summary(arm_runs) do
    outcomes = Enum.map(arm_runs, &outcome/1)
    reached = Enum.filter(outcomes, & &1.reached)
    {succeeded, counted} = upper_steps(arm_runs)

    %{
      "runs" => length(outcomes),
      "reached" => length(reached),
      "moves_total" => outcomes |> Enum.map(& &1.moves) |> Enum.sum(),
      "moves_of_reached" => reached |> Enum.map(& &1.moves) |> Enum.sort(),
      "upper_steps_counted" => counted,
      "upper_steps_succeeded" => succeeded
    }
  end

  defp outcome(rows) do
    last = List.last(rows)
    reached = last["terminal"] == true and length(rows) <= @budget
    %{reached: reached, moves: if(reached, do: length(rows), else: @budget)}
  end

  defp upper_steps(arm_runs) do
    Enum.reduce(arm_runs, {0, 0}, fn rows, acc ->
      steps = Enum.filter(rows, &(&1["upper_ran"] == true))

      steps
      |> Enum.zip(Enum.drop(steps, 1))
      |> Enum.reduce(acc, fn {step, next}, {succeeded, counted} ->
        hit? = next["current_region"] == named(step["m"])
        {succeeded + if(hit?, do: 1, else: 0), counted + 1}
      end)
    end)
  end

  defp named(m) do
    {_p, region} = m |> Enum.with_index() |> Enum.max_by(fn {p, i} -> {p, -i} end)
    region
  end

  # Differences of shares in whole numbers: k_h/n_h - k_x/n_x >= 3/10.
  defp gates(arms) do
    h = arms["#{@main_maze}/H"]
    f0 = arms["#{@main_maze}/F0"]
    r = arms["#{@main_maze}/R"]

    %{
      "W1" => h && 10 * h["reached"] >= 9 * h["runs"],
      "W2" => h && f0 && by_30_points?(h, f0),
      "W3" => h && r && by_30_points?(h, r)
    }
  end

  defp by_30_points?(a, b) do
    10 * (a["reached"] * b["runs"] - b["reached"] * a["runs"]) >= 3 * a["runs"] * b["runs"]
  end
end

case System.argv() do
  [path] ->
    if String.ends_with?(path, ".jsonl") and File.regular?(path),
      do: path |> L5Recompute.recompute() |> JSON.encode!() |> IO.puts()

  _ ->
    :ok
end
