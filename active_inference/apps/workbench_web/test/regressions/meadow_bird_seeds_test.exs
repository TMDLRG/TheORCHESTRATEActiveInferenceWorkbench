defmodule WorkbenchWeb.Regressions.MeadowBirdSeedsTest do
  @moduledoc """
  The Bird Meadow page built every bird with the default `rng_seed` (0). A bird's
  draw depends only on its seed, the tick and its action probabilities, so birds
  with the same beliefs chose the same action on every tick. Two ConvergentBirds
  with different songs never learn anything from each other's song, and moved in
  step for a whole run.

  The page now gives each bird its own seed, its number on the page, so the same
  placement still replays the same run.
  """
  use WorkbenchWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  @moduletag timeout: 240_000
  @ticks 12

  test "two birds with different songs do not choose the same action on every tick", %{conn: conn} do
    %{actions: %{1 => first, 2 => second}, seeds: seeds} = run(conn)

    assert length(first) == @ticks and length(second) == @ticks

    same = Enum.count(Enum.zip(first, second), fn {a, b} -> a == b end)
    assert same < @ticks, "both birds chose #{inspect(first)}"
    assert seeds[1] != seeds[2]
  end

  test "the same placement replays the same run, and the page says so", %{conn: conn} do
    assert run(conn).actions == run(conn).actions

    {:ok, view, _} = live(conn, "/labs/meadow")
    html = render_click(view, "place_bird", %{"col" => "0", "row" => "0"})
    assert html =~ "the same birds on the same tiles replay the same run"
  end

  # Two ConvergentBirds on the 4x4 meadow, songs t1 and t3, stepped @ticks times
  # through the page. Returns each bird's actions by its number on the page.
  defp run(conn) do
    {:ok, view, _} = live(conn, "/labs/meadow")
    render_click(view, "select_meadow", %{"id" => "bird_meadow_4x4"})
    render_click(view, "place_bird", %{"col" => "0", "row" => "0"})
    render_click(view, "select_token", %{"token" => "t3"})
    render_click(view, "place_bird", %{"col" => "3", "row" => "3"})
    render_click(view, "start", %{})
    render_click(view, "pause", %{})
    finish_step(view)

    episode = assigns(view).episode_pid

    Enum.each(1..(@ticks * 2), fn _ ->
      if :sys.get_state(episode).steps < @ticks do
        render_click(view, "step", %{})
        finish_step(view)
      end
    end)

    state = :sys.get_state(episode)
    number = Map.new(assigns(view).placed, &{&1.agent_id, &1.index})

    actions =
      state.history
      |> Enum.filter(&(&1.t <= @ticks))
      |> Enum.sort_by(& &1.t)
      |> Enum.group_by(&number[&1.agent_id], &kind(&1.action))

    seeds =
      Map.new(state.agents, fn {id, bird} -> {number[id], bird.agent.state.bundle.rng_seed} end)

    render_click(view, "stop", %{})
    %{actions: actions, seeds: seeds}
  end

  # Each bird sings only its own song, so compare "sang", not which song.
  defp kind(action) do
    if String.starts_with?(Atom.to_string(action), "sing_"), do: :sing, else: action
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # The step runs in a task; it has answered the page once it is gone.
  defp finish_step(view) do
    with %Task{pid: pid} <- assigns(view).step_task do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, _, _}, 60_000
    end
  end
end
