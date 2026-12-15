defmodule ActiveInferenceCore.CostToGoTest do
  @moduledoc """
  A plan that cannot reach the preferred outcome used to be scored only by what it meets on
  the way, so every such plan looked alike and the agent wandered. `cost_to_go/5` values the
  belief a plan ends in by the expected free energy still to come.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.{DiscreteTime, Math}

  # A line of `n` tiles; tile n-1 is preferred. Observation = tile (slightly noisy).
  defp line(n, opts \\ []) do
    a =
      for o <- 0..(n - 1), do: for(s <- 0..(n - 1), do: if(o == s, do: 0.9, else: 0.1 / (n - 1)))

    move = fn step ->
      for s2 <- 0..(n - 1) do
        for s1 <- 0..(n - 1), do: if(s2 == min(max(s1 + step, 0), n - 1), do: 1.0, else: 0.0)
      end
    end

    c = Math.log_eps(Math.softmax(for o <- 0..(n - 1), do: if(o == n - 1, do: 3.0, else: 0.0)))
    d = for s <- 0..(n - 1), do: if(s == 1, do: 1.0, else: 0.0)

    Map.merge(
      %{
        a: a,
        b: %{left: move.(-1), right: move.(1)},
        c: c,
        d: d,
        e: nil,
        actions: [:left, :right],
        policies: [[:left], [:right]],
        horizon: 1
      },
      Map.new(opts)
    )
  end

  defp g(m), do: DiscreteTime.choose_action(m, %{}, [], 0).g

  test "each extra step is the best action's next-state EFE plus what follows it" do
    m = line(5)
    [v0, v1, v2] = DiscreteTime.cost_to_go(m.a, m.b, m.c, 2)
    assert v0 == List.duplicate(0.0, 5)

    # Brute force: the cheapest two-step sequence from a known tile.
    step = fn s, a -> Enum.find_index(m.b[a], &(Enum.at(&1, s) == 1.0)) end

    efe = fn s ->
      chain = [for(i <- 0..4, do: if(i == s, do: 1.0, else: 0.0))]
      DiscreteTime.expected_free_energy(chain, m.a, m.c).total
    end

    for s <- 0..4 do
      one = for a <- m.actions, do: efe.(step.(s, a))

      two =
        for a <- m.actions, b <- m.actions, do: efe.(step.(s, a)) + efe.(step.(step.(s, a), b))

      assert_in_delta Enum.at(v1, s), Enum.min(one), 1.0e-9
      assert_in_delta Enum.at(v2, s), Enum.min(two), 1.0e-9
    end
  end

  test "a goal beyond the plan gives no direction without look-ahead, and does with it" do
    [left, right] = g(line(9))
    assert_in_delta left, right, 1.0e-9

    [left, right] = g(line(9, lookahead: 10))
    assert right < left - 1.0
  end

  test "look-ahead 0 is exactly the textbook score" do
    assert g(line(9)) == g(line(9, lookahead: 0))
  end

  test "without preferences look-ahead adds the same amount to every plan, learning or not" do
    flat = line(9, c: List.duplicate(-:math.log(9), 9))

    # Tiles to the left are well known, those to the right hardly at all.
    counts =
      for row <- flat.a,
          do:
            row
            |> Enum.with_index()
            |> Enum.map(fn {p, s} -> if(s < 2, do: 50.0, else: 0.5) * p end)

    learning = Map.merge(flat, %{learning_enabled: true, dirichlet_a_counts: counts})

    for m <- [flat, learning] do
      [l0, r0] = g(m)
      [l1, r1] = g(Map.put(m, :lookahead, 10))
      assert_in_delta l1 - l0, r1 - r0, 1.0e-9
    end
  end

  describe "an agent that has to find out which side the reward is on" do
    # Place: 0 fork, 1 half-way, 2 the cue, 3 left, 4 right (final); the reward is on the
    # left in even states and on the right in odd ones. Only the cue tells which.
    defp fork(opts) do
      states = for place <- 0..4, side <- 0..1, do: {place, side}

      # nothing, cue left, cue right, reward, loss
      seen = fn
        {2, side} -> 1 + side
        {3, side} -> 3 + side
        {4, side} -> 4 - side
        _ -> 0
      end

      go = fn
        {p, s}, _ when p >= 3 -> {p, s}
        at, :stay -> at
        {p, s}, :to_cue -> {min(p + 1, 2), s}
        {0, s}, :left -> {3, s}
        {0, s}, :right -> {4, s}
        {p, s}, _back -> {p - 1, s}
      end

      actions = [:stay, :to_cue, :left, :right]
      depth = opts[:depth]

      %{
        a: for(o <- 0..4, do: for(s <- states, do: if(seen.(s) == o, do: 0.984, else: 0.004))),
        b:
          Map.new(actions, fn u ->
            {u,
             for(t <- states, do: for(s <- states, do: if(go.(s, u) == t, do: 1.0, else: 0.0)))}
          end),
        c: Math.log_eps(Math.softmax([0.0, 0.0, 0.0, 2.0, -4.0])),
        # Half-way to the cue, side unknown.
        d: for({p, _} <- states, do: if(p == 1, do: 0.5, else: 0.0)),
        e: nil,
        actions: actions,
        policies:
          Enum.reduce(1..depth, [[]], fn _, acc -> for(p <- acc, u <- actions, do: p ++ [u]) end),
        horizon: depth,
        lookahead: opts[:lookahead],
        action_selection: :argmax,
        softmax_temperature: 1.0
      }
    end

    defp first(opts), do: DiscreteTime.choose_action(fork(opts), %{}, [], 0).action

    test "look-ahead lets it look when its plan is long enough to use the cue" do
      for n <- [0, 3, 30], do: assert(first(depth: 4, lookahead: n) == :to_cue)
    end

    # A documented limit, not a wish: change it only together with the docs of cost_to_go/5.
    test "look-ahead can keep it from looking when the plan is too short for that" do
      assert first(depth: 2, lookahead: 0) == :to_cue
      refute first(depth: 2, lookahead: 30) == :to_cue
    end
  end
end
