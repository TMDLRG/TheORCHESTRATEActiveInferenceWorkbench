defmodule WorkbenchWeb.Regressions.Issue269270271A11yTest do
  @moduledoc """
  #269 the per-tick Steps counter was a live region (announced ~7x/s).
  #270 trajectory grid had no semantics, walls were not described, 9 px belief
  labels fell below 4.5:1, the narrator voice <select> was unlabelled.
  #271 caption lookup used the build machine's source path, so releases had none.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [269, 270, 271]

  alias WorkbenchWeb.Book.Captions
  alias WorkbenchWeb.Components.{MazeView, PolicyVisual}

  @root Path.expand("../..", __DIR__)

  @maze %{
    name: "demo",
    width: 3,
    height: 2,
    goal: {2, 1},
    grid: %{{1, 0} => :wall, {1, 1} => :wall}
  }

  describe "#269 live regions" do
    test "the per-tick step counter is not a live region; only completion is announced" do
      src = File.read!(Path.join(@root, "lib/workbench_web/live/labs_live/run.ex"))
      refute src =~ ~s(<p role="status">Steps:)

      # exactly one status region, and its text only exists once the run is terminal
      assert [_] = Regex.scan(~r/role="status"/, src)
      assert src =~ "if @summary.terminal?, do: \"Goal reached after"
    end
  end

  describe "#270 semantics and contrast" do
    test "the maze text alternative lists the walls" do
      text = MazeView.describe_maze(@maze, {0, 0})
      assert text =~ "2 walls: column 2, row 1; column 2, row 2."
      assert MazeView.describe_walls(%{@maze | grid: %{}}) == "No walls."
    end

    test "the trajectory has a text alternative with step order, revisits and walls" do
      markers = [{2, 0, {"2,3", true}}, {0, 0, {"1", false}}]
      text = PolicyVisual.describe_trajectory(@maze, markers)

      assert text =~
               "step 1 at column 1, row 1; step 2 and 3 at column 3, row 1 (visited more than once)"

      assert text =~ "2 walls"

      src = File.read!(Path.join(@root, "lib/workbench_web/components/policy_visual.ex"))
      assert src =~ ~s(role="img")
      assert src =~ "aria-label={describe_trajectory"
    end

    test "belief labels meet 4.5:1 for every tile opacity (9 px text)" do
      for i <- 4..100 do
        alpha = i / 100

        assert MazeView.belief_contrast(alpha) >= 4.5,
               "alpha #{alpha}: #{MazeView.belief_contrast(alpha)}"
      end
    end

    test "the narrator voice select is labelled" do
      js = File.read!(Path.join(@root, "priv/static/assets/app.js"))
      assert js =~ ~s|voiceSel.setAttribute("aria-label", "Narrator voice")|
    end
  end

  describe "#271 captions in a release layout" do
    test "the caption directory comes from the application's priv dir, not __DIR__" do
      expected = Path.join(List.to_string(:code.priv_dir(:workbench_web)), "static/book/captions")
      assert Captions.dir() == expected
      refute File.read!(Path.join(@root, "lib/workbench_web/book/captions.ex")) =~ "@dir"
    end

    test "a missing caption degrades quietly to nil" do
      assert Captions.track_url("no_such_file.mp3") == nil
    end
  end
end
