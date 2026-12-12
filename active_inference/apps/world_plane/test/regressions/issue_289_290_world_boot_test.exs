defmodule WorldPlane.Regressions.Issue289And290WorldBootTest do
  use ExUnit.Case, async: false
  @moduletag issue: [289, 290]

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Engine, Maze, WorldRegistry}

  defp maze, do: WorldPlane.Worlds.tiny_open_goal()
  defp rid, do: "i289-#{System.unique_integer([:positive])}"

  describe "#289 blanket and run id validated at boot" do
    test "Engine and WorldRegistry refuse malformed blankets with a boot error" do
      Process.flag(:trap_exit, true)
      base = Blanket.maze_default()

      bad = [
        {%{base | observation_channels: nil}, :observation_channels},
        {%{base | observation_channels: []}, :observation_channels},
        {%{base | action_vocabulary: nil}, :action_vocabulary},
        {%{base | action_vocabulary: []}, :action_vocabulary},
        {%{base | channel_specs: nil}, :channel_specs}
      ]

      for {b, field} <- bad do
        assert {:error, {:invalid_blanket, ^field}} =
                 Engine.start_link(maze: maze(), blanket: b, run_id: rid())

        assert {:error, {:invalid_blanket, ^field}} =
                 WorldRegistry.boot(:tiny_open_goal, blanket: b)
      end

      assert {:error, {:unsupported_actions, [:teleport]}} =
               WorldRegistry.boot(:tiny_open_goal,
                 blanket: %{base | action_vocabulary: [:teleport]}
               )
    end

    test "a direct Engine start rejects a non-binary run id" do
      Process.flag(:trap_exit, true)

      assert {:error, {:invalid_run_id, :atom_id}} =
               Engine.start_link(maze: maze(), run_id: :atom_id)
    end

    test "a valid blanket still boots and steps" do
      {:ok, pid} = Engine.start_link(maze: maze(), run_id: rid())

      assert {:ok, _} =
               Engine.apply_action(pid, %ActionPacket{t: 0, action: :move_east, agent_id: "x"})
    end
  end

  describe "#289 Maze.from_rows" do
    test "rejects ragged, empty, unknown-glyph, multiple/missing S and G, start == goal" do
      for {rows, why} <- [
            {["#####", "#S..#", "#.#G", "#####"], :ragged_rows},
            {[], :no_rows},
            {["", ""], :empty_rows},
            {["#####", "#SXG#", "#####"], :unknown_glyphs},
            {["SGS", "G.G"], :start_count},
            {["#S.#"], :goal_count},
            {["#.G#"], :start_count},
            {["#SG#", "#SG#"], :start_count}
          ] do
        assert {:error, reason} = Maze.new(:t, "t", rows, "d")
        assert elem_or_atom(reason) == why, "#{inspect(rows)} -> #{inspect(reason)}"
        assert_raise ArgumentError, fn -> Maze.from_rows(:t, "t", rows, "d") end
      end
    end

    test "every shipped maze is still valid and an absent cell is never walkable" do
      for m <- WorldPlane.Worlds.all(), do: assert(m.start != m.goal)
      m = maze()
      assert Maze.tile_at(%{m | grid: Map.delete(m.grid, {1, 1})}, {1, 1}) == :wall
    end
  end

  describe "#290 history_limit" do
    setup do
      old = Application.get_env(:world_plane, :history_limit)

      on_exit(fn ->
        if old == nil,
          do: Application.delete_env(:world_plane, :history_limit),
          else: Application.put_env(:world_plane, :history_limit, old)
      end)
    end

    test "invalid limits are boot errors; nil means the default" do
      Process.flag(:trap_exit, true)

      for bad <- [-1, 2.5, "10", :x] do
        Application.put_env(:world_plane, :history_limit, bad)

        assert {:error, {:invalid_history_limit, ^bad}} =
                 Engine.start_link(maze: maze(), run_id: rid())
      end

      Application.put_env(:world_plane, :history_limit, nil)
      assert {:ok, _} = Engine.start_link(maze: maze(), run_id: rid())
    end

    test "a limit of 2 keeps the NEWEST two entries" do
      Application.put_env(:world_plane, :history_limit, 2)
      {:ok, pid} = Engine.start_link(maze: WorldPlane.Worlds.corridor_turns(), run_id: rid())

      for a <- [:move_east, :move_east, :move_south, :move_south],
          do: Engine.apply_action(pid, %ActionPacket{t: 0, action: a, agent_id: "x"})

      assert length(Engine.peek(pid).history) == 2
      assert List.last(Engine.peek(pid).history).t == 4
    end
  end

  describe "#290 Guide" do
    test "the Guide example runner offers every registered maze" do
      src =
        File.read!(
          Path.join([
            __DIR__,
            "../../../workbench_web/lib/workbench_web/live/guide_live/examples.ex"
          ])
        )

      assert src =~ "WorldPlane.Worlds.all()"
      refute src =~ "~w(tiny_open_goal corridor_turns"
    end
  end

  defp elem_or_atom(r) when is_tuple(r), do: elem(r, 0)
  defp elem_or_atom(r), do: r
end
