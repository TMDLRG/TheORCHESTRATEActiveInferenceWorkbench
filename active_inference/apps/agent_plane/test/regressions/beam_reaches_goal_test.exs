defmodule AgentPlane.Regressions.BeamReachesGoalTest do
  @moduledoc """
  The beam ranked the starts of plans only by the steps already in them, so on mazes whose
  goal is several steps off it dropped the route and never arrived, at any width or horizon.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder}
  alias AgentPlane.Actions.{Plan, SophisticatedPlan}
  alias SharedContracts.Blanket

  # forked_paths, and deceptive_dead_end (agent_plane may not depend on the world plane).
  @forked ~w(####### #S....# #.###.# #.#.#.# #...#G# #######)
  @deceptive ~w(####### #.....# #.###.# #S..#G# #.###.# #######)

  defp idx(rows, ch) do
    rows |> Enum.join() |> String.graphemes() |> Enum.find_index(&(&1 == ch))
  end

  defp agent(rows, opts) do
    walls = for {"#", i} <- rows |> Enum.join() |> String.graphemes() |> Enum.with_index(), do: i

    bundle =
      [
        width: 7,
        height: 6,
        start_idx: idx(rows, "S"),
        goal_idx: idx(rows, "G"),
        walls: walls,
        blanket: Blanket.maze_default(),
        horizon: 2,
        policy_depth: 2,
        preference_strength: 2.0,
        action_selection: :argmax
      ]
      |> Keyword.merge(opts)
      |> BundleBuilder.for_maze()

    ActiveInferenceAgent.fresh("beam", bundle, Blanket.maze_default(), goal_idx: idx(rows, "G"))
  end

  # Walk the map the agent itself believes in, always certain of its tile.
  defp walk(rows, planner, opts \\ []) do
    a = agent(rows, opts)
    goal = idx(rows, "G")

    Enum.reduce_while(0..12, idx(rows, "S"), fn t, at ->
      if at == goal do
        {:halt, {:goal, t}}
      else
        q = for i <- 0..41, do: if(i == at, do: 1.0, else: 0.0)

        st = %{
          a.state
          | marginal_state_belief: q,
            prior_state_belief: q,
            prior_for_t: t,
            t: t,
            beliefs: %{}
        }

        {next, []} = ActiveInferenceAgent.cmd(%{a | state: st}, planner)
        column = Enum.map(a.state.bundle.b[next.state.last_action], &Enum.at(&1, at))
        {:cont, column |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)}
      end
    end)
  end

  defp beam(h),
    do: {SophisticatedPlan, %{horizon: h, tree_policy: "beam", beam_width: 8, discount: 0.95}}

  test "a beam whose horizon reaches past the goal takes the shortest route" do
    assert walk(@forked, beam(9)) == {:goal, 7}
    assert walk(@deceptive, beam(9)) == {:goal, 8}
  end

  test "look-ahead finds the goal when the plans are too short for it" do
    assert walk(@forked, beam(4), lookahead: 12) == {:goal, 7}
    assert walk(@forked, Plan, lookahead: 12) == {:goal, 7}
    assert walk(@deceptive, Plan, lookahead: 12) == {:goal, 8}
  end

  test "a shallow plan without look-ahead does not reach it (what the labs compare)" do
    assert is_integer(walk(@forked, Plan))
    assert is_integer(walk(@deceptive, Plan))
  end

  test "a beam reads preferences that change over time at the right step" do
    %{state: st} = agent(@forked, [])
    flat = Enum.map(st.bundle.c, fn _ -> -:math.log(length(st.bundle.c)) end)

    score = fn c ->
      SophisticatedPlan.score_prefixes(put_in(st.bundle.c, c), params(), [
        [:move_south, :move_south]
      ])
    end

    # C at step 0 is the present, which no plan can change.
    refute score.([flat, flat, st.bundle.c]) == score.([flat, st.bundle.c, flat])
    assert score.([st.bundle.c, flat, flat]) == score.([flat, flat, flat])
    assert score.([flat, st.bundle.c, st.bundle.c]) == score.(st.bundle.c)
  end

  defp params, do: %{horizon: 2, tree_policy: "beam", beam_width: 8, discount: 0.95}

  test "lookahead is validated" do
    for bad <- [-1, 1.5, "3", 201] do
      assert_raise ArgumentError, ~r/lookahead/, fn -> agent(@forked, lookahead: bad) end
    end
  end
end
