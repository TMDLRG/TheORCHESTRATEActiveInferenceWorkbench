defmodule WorkbenchWeb.Regressions.Issue107MeadowPageTest do
  @moduledoc "#107: the Bird Meadow page says that a tick failed and pauses the run."
  use WorkbenchWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  @moduletag issue: 107
  @moduletag :capture_log

  defmodule Refuses do
    @moduledoc false
    def to_obs_vector(_), do: raise("unreadable observation")
  end

  test "a failed tick is shown and pauses the run; the next good step clears it", %{conn: conn} do
    {:ok, view, _} = live(conn, "/labs/meadow")
    render_click(view, "select_tier", %{"tier" => "simple"})
    render_click(view, "place_bird", %{"col" => "0", "row" => "0"})
    render_click(view, "start", %{})
    render_click(view, "pause", %{})
    finish_step(view)

    adapter = replace_adapter(view, Refuses)
    before = assigns(view).snapshot.steps

    render_click(view, "resume", %{})
    send(view.pid, :tick)
    finish_step(view)

    html = render(view)
    assert html =~ "This step failed and no bird moved"
    assert html =~ "unreadable observation"
    assert %{auto_running?: false, status: :paused, snapshot: %{steps: ^before}} = assigns(view)

    replace_adapter(view, adapter)
    render_click(view, "step", %{})
    finish_step(view)

    refute render(view) =~ "This step failed"
    assert assigns(view).snapshot.steps == before + 1
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # Gives every bird another observation adapter; returns the one it had.
  defp replace_adapter(view, adapter) do
    episode = assigns(view).episode_pid
    [%{agent: agent} | _] = Map.values(:sys.get_state(episode).agents)

    :sys.replace_state(episode, fn state ->
      update_in(state.agents, fn agents ->
        Map.new(agents, fn {id, bird} ->
          {id, put_in(bird.agent.state.bundle[:obs_adapter], adapter)}
        end)
      end)
    end)

    agent.state.bundle[:obs_adapter]
  end

  # The step runs in a task; it has answered the page once it is gone.
  defp finish_step(view) do
    with %Task{pid: pid} <- assigns(view).step_task do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, _, _}, 60_000
    end
  end
end
