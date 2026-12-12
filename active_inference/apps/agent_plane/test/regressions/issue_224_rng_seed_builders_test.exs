defmodule AgentPlane.Regressions.Issue224Test do
  @moduledoc """
  #224: only `for_maze` forwarded `rng_seed`; the other builders dropped it, and `for_maze`'s
  default of 0 made every "statistical" episode the same trajectory. Every builder now carries
  `:rng_seed`; an unspecified seed is drawn per bundle so independent runs differ, while an
  explicit seed reproduces exactly.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}

  @moduletag issue: [224]

  defp builders do
    [
      maze: fn o ->
        BundleBuilder.for_maze(
          [
            width: 3,
            height: 3,
            start_idx: 0,
            goal_idx: 8,
            walls: [],
            blanket: %{action_vocabulary: [:move_north, :move_south]},
            horizon: 1,
            policy_depth: 1
          ] ++ o
        )
      end,
      birdsong: fn o -> Birdsong.build([horizon: 1, policy_depth: 1] ++ o) end,
      cue_task: fn o -> CueTask.build(o) end,
      meadow_simple: fn o -> Meadow.simple([width: 4, height: 4, preferred_token: :t1] ++ o) end,
      meadow_complex: fn o -> Meadow.complex([width: 4, height: 4, preferred_token: :t1] ++ o) end,
      meadow_resonant: fn o ->
        Meadow.resonant([width: 4, height: 4, preferred_token: :t1] ++ o)
      end,
      meadow_convergent: fn o ->
        Meadow.convergent([width: 4, height: 4, preferred_token: :t1] ++ o)
      end
    ]
  end

  for name <- [
        :maze,
        :birdsong,
        :cue_task,
        :meadow_simple,
        :meadow_complex,
        :meadow_resonant,
        :meadow_convergent
      ] do
    test "#{name}: forwards an explicit :rng_seed" do
      b = Keyword.fetch!(builders(), unquote(name)).(rng_seed: 4242)
      assert b.rng_seed == 4242
    end

    test "#{name}: an unspecified seed is an integer and differs between bundles" do
      f = Keyword.fetch!(builders(), unquote(name))
      seeds = for _ <- 1..6, do: f.([]).rng_seed
      assert Enum.all?(seeds, &is_integer/1)
      assert length(Enum.uniq(seeds)) > 1
    end
  end
end
