# Independent recomputation of the Complex and Resonant experiments from their traces.
#
#   elixir song_experiment_recompute.exs <directory holding trace_*.csv>
#
# Plain Elixir: it loads none of the project and shares no code with the harness
# (`song_experiment_test.exs`). It reads the trace files alone and recomputes the
# mean distances (M1), K, the measure of singing right after a heard song (both
# of its parts) and every gate, with its own random sign flips (another seed and
# another generator than the harness uses). Design:
# `docs/decisions/bird-meadow-complex-resonant.md`, section 4.

defmodule Recompute do
  @flips 20_000

  def main([dir]) do
    rows =
      dir
      |> File.ls!()
      |> Enum.filter(&(String.starts_with?(&1, "trace_") and String.ends_with?(&1, ".csv")))
      |> Enum.sort()
      |> Enum.flat_map(fn file ->
        [header | lines] =
          dir |> Path.join(file) |> File.read!() |> String.split(["\r\n", "\n"], trim: true)

        keys = String.split(header, ",")
        Enum.map(lines, fn line -> keys |> Enum.zip(String.split(line, ",")) |> Map.new() end)
      end)

    IO.puts("rows read: #{length(rows)}")
    by_run = Enum.group_by(rows, &{&1["tier"], &1["arm"], String.to_integer(&1["seed"])})

    per_seed = fn tier, arm, f ->
      for {{^tier, ^arm, seed}, run} <- by_run, into: %{}, do: {seed, f.(run)}
    end

    # ---- Complex ----
    m1 = fn run ->
      ds = for r <- run, r["bird"] == "a", do: String.to_integer(r["distance"])
      Enum.sum(ds) / length(ds)
    end

    [same, different, walk, follower] =
      Enum.map(~w(same different random_walk follower), &per_seed.("complex", &1, m1))

    for {name, m} <- [same: same, different: different, random_walk: walk, follower: follower] do
      IO.puts("complex #{name}: M1 = #{fmt(avg(Map.values(m)))} over #{map_size(m)} runs")
    end

    show("complex valid: random_walk - follower", diffs(walk, follower))
    show("complex C1: different - same", diffs(different, same))
    show("complex C2: random_walk - same", diffs(walk, same))

    for {arm, mine?} <- [{"same", true}, {"different", false}] do
      ks =
        for {{"complex", ^arm, _seed}, run} <- by_run,
            {_bird, own} <- Enum.group_by(run, & &1["bird"]),
            Enum.any?(own, &(&1["heard_amp"] != "silence")) do
          last = Enum.max_by(own, &String.to_integer(&1["tick"]))

          case last["p_mine"] do
            "" -> nil
            text -> if mine?, do: String.to_float(text), else: 1.0 - String.to_float(text)
          end
        end

      if nil in ks,
        do: IO.puts("complex K #{arm}: the trace holds no such belief (stand-in birds)"),
        else:
          IO.puts("complex K #{arm}: #{fmt(avg(ks))} over #{length(ks)} birds that heard a song")
    end

    # ---- Resonant ----
    reply = fn run ->
      parts =
        for {_bird, own} <- Enum.group_by(run, & &1["bird"]) do
          own = Enum.sort_by(own, &String.to_integer(&1["tick"]))

          one_bird(
            Enum.map(own, &(&1["heard_amp"] != "silence")),
            Enum.map(own, &(&1["sang"] == "1"))
          )
        end

      {avg(Enum.map(parts, &elem(&1, 0))), avg(Enum.map(parts, &elem(&1, 1))),
       avg(Enum.map(parts, &elem(&1, 2)))}
    end

    arms = ~w(same different no_raise any_song flat answerer walk4)
    full = Map.new(arms, &{&1, per_seed.("resonant", &1, reply)})

    net =
      Map.new(full, fn {arm, m} -> {arm, Map.new(m, fn {seed, {r, _, _}} -> {seed, r} end)} end)

    for arm <- arms do
      values = Map.values(full[arm])

      IO.puts(
        "resonant #{arm}: Reply = #{fmt(avg(Enum.map(values, &elem(&1, 0))))} (raw #{fmt(avg(Enum.map(values, &elem(&1, 1))))}, " <>
          "shifted #{fmt(avg(Enum.map(values, &elem(&1, 2))))}) over #{length(values)} runs"
      )
    end

    show("resonant valid: answerer", Map.values(net["answerer"]))
    IO.puts("resonant valid: walk4 mean = #{fmt(avg(Map.values(net["walk4"])))}")
    show("resonant S1: same", Map.values(net["same"]))
    show("resonant S2: same - no_raise", diffs(net["same"], net["no_raise"]))
    show("resonant S3: same - different", diffs(net["same"], net["different"]))
    show("resonant S4: same - flat", diffs(net["same"], net["flat"]))
    show("resonant U1: same - any_song", diffs(net["same"], net["any_song"]))
  end

  def main(_), do: IO.puts("usage: elixir song_experiment_recompute.exs <trace directory>")

  defp avg([]), do: 0.0
  defp avg(xs), do: Enum.sum(xs) / length(xs)
  defp fmt(x), do: :erlang.float_to_binary(x * 1.0, decimals: 4)
  defp diffs(a, b), do: for({seed, x} <- a, Map.has_key?(b, seed), do: x - Map.fetch!(b, seed))

  defp show(label, values) do
    IO.puts(
      "#{label}: mean = #{fmt(avg(values))}, one-sided p = #{:erlang.float_to_binary(p_value(values), decimals: 5)}, n = #{length(values)}"
    )
  end

  # One-sided sign-flip p-value, with this script's own generator and seed.
  defp p_value(values) do
    :rand.seed(:exro928ss, {11, 2026, 1217})
    observed = avg(values)

    hits =
      Enum.count(1..@flips, fn _ ->
        flipped = Enum.map(values, fn v -> if :rand.uniform(2) == 1, do: v, else: -v end)
        avg(flipped) >= observed - 1.0e-12
      end)

    (hits + 1) / (@flips + 1)
  end

  # {net, raw, shifted} for one bird: tuples so the arithmetic is by position.
  defp one_bird(heard, sings) do
    case Enum.find_index(heard, & &1) do
      nil ->
        {0.0, 0.0, 0.0}

      first ->
        h = heard |> Enum.drop(first) |> List.to_tuple()
        s = sings |> Enum.drop(first) |> List.to_tuple()
        n = tuple_size(h)

        case gap(for i <- 0..(n - 1)//1, do: {elem(s, i), elem(h, i)}) do
          nil ->
            {0.0, 0.0, 0.0}

          raw ->
            nulls =
              for k <- [5, 6, 7, 8, -5, -6, -7, -8],
                  pairs =
                    for(
                      i <- 0..(n - 1)//1,
                      j = i - k,
                      j >= 0 and j < n,
                      do: {elem(s, i), elem(h, j)}
                    ),
                  g = gap(pairs),
                  g != nil,
                  do: g

            {raw - avg(nulls), raw, avg(nulls)}
        end
    end
  end

  # Share of heard ticks sung on, minus share of silent ticks sung on; nil if either is empty.
  defp gap(pairs) do
    on = for {s, true} <- pairs, do: s
    off = for {s, false} <- pairs, do: s

    if on == [] or off == [],
      do: nil,
      else: Enum.count(on, & &1) / length(on) - Enum.count(off, & &1) / length(off)
  end
end

Recompute.main(System.argv())
