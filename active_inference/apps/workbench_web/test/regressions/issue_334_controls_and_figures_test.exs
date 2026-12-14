defmodule WorkbenchWeb.Regressions.Issue334Test do
  @moduledoc """
  #334: the pressed control was `disabled` during a step, which throws the keyboard
  focus away, and Stop did not work until the step was done. The book's figures had an
  `alt` that only said that there was no description.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.Book.{FigureDescriptions, Sessions}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 334
  @owner "owner-334-abcdefghijklmnop"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn, do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => @owner})
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # Each page with a running episode, and the name of its Stop event.
  defp page(:labs) do
    {:ok, v, _} = live(conn(), "/labs?recipe=pomdp-tiny-corridor")
    render_click(v, "create_episode", %{})
    {v, "stop", assigns(v).episode_pid}
  end

  defp page(:world) do
    {:ok, v, _} = live(conn(), "/world")
    render_click(v, "create_episode", %{})
    {v, "stop", assigns(v).episode_pid}
  end

  defp page(:studio) do
    {:ok, v, _} = live(conn(), "/studio/new?recipe=pomdp-tiny-corridor")
    render_click(v, "start_from_recipe", %{})
    {path, _} = assert_redirect(v)
    {:ok, v, _} = live(conn(), path)
    sid = path |> String.split("/") |> List.last()
    [{pid, _}] = Registry.lookup(WorkbenchWeb.Episode.Registry, sid)
    {v, "stop_episode", pid}
  end

  # The episode is in the middle of something and reads no message, as during a step
  # that takes forever.
  defp keep_busy(episode) do
    test = self()

    spawn(fn ->
      :sys.replace_state(
        episode,
        fn _ ->
          send(test, :busy)
          receive do: (:never -> :ok)
        end,
        :infinity
      )
    end)

    assert_receive :busy, 2_000
  end

  defp off?(v, event), do: has_element?(v, "button[phx-click=#{event}][aria-disabled=true]")

  for page <- [:labs, :world, :studio] do
    describe "#{page}" do
      @page page

      test "no control is ever `disabled`, so none loses the focus" do
        {v, stop, _} = page(@page)
        controls = ["step", "run_all", "pause", "reset", stop]

        check = fn ->
          for c <- controls, do: refute(has_element?(v, "button[phx-click=#{c}][disabled]"), c)
        end

        check.()
        render_click(v, "step", %{})
        check.()
        render_async(v, 10_000)
        check.()
        render_click(v, stop, %{})
        check.()
        for c <- controls, do: assert(off?(v, c), c)

        # A click on an "off" control does nothing.
        html = render(v)
        for c <- controls, do: render_click(v, c, %{})
        assert render(v) == html
      end

      test "during a long step the page answers, and Stop stops" do
        {v, stop, episode} = page(@page)
        keep_busy(episode)
        ref = Process.monitor(episode)

        assert render_click(v, "step", %{}) =~ "Computing the step"
        assert off?(v, "step") and off?(v, "run_all")
        refute off?(v, stop)

        {us, html} = :timer.tc(fn -> render_click(v, stop, %{}) end)
        assert us < 4_000_000, "Stop waited for the step"
        assert_receive {:DOWN, ^ref, :process, ^episode, _}, 2_000
        refute html =~ "Computing the step"
        assert off?(v, stop)
        refute render(v) =~ "unexpectedly"
      end

      test "Reset during a step takes effect when the step is done" do
        {v, _, episode} = page(@page)
        render_click(v, "step", %{})
        render_async(v, 10_000)
        assert assigns(v).summary.steps == 1

        :ok = :sys.suspend(episode)
        render_click(v, "step", %{})
        render_click(v, "reset", %{})
        :ok = :sys.resume(episode)
        render_async(v, 10_000)
        assert %{summary: %{steps: 0}, history: [], stepping?: false} = assigns(v)
        refute assigns(v).reset_pending?
      end

      test "Run goes on until Pause, with the controls it needs" do
        {v, _, _} = page(@page)
        render_click(v, "run_all", %{})
        assert off?(v, "run_all") and off?(v, "step")
        refute off?(v, "pause")
        refute render(v) =~ "Computing the step"
        render_async(v, 10_000)
        assert assigns(v).summary.steps >= 1
        render_click(v, "pause", %{})
        render_async(v, 10_000)
        assert off?(v, "pause")
        refute off?(v, "reset")
      end
    end
  end

  # In the browser a block that appears above the controls has them rebuilt, which takes
  # the focus too; the messages therefore have a place that is always there.
  test "a message does not change the elements around the controls" do
    for {page, place} <- [labs: "#labs-error", studio: "#studio-run-error", world: "#flashes"] do
      {v, _, episode} = page(page)
      assert has_element?(v, place)

      assert v |> element(place) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text() =~
               ~r/^\s*$/

      :ok = WorkbenchWeb.Episode.stop(episode)
      render_click(v, "step", %{})
      render_async(v, 5_000)
      assert v |> element(place) |> render() =~ ~r/ended|no longer|Create a new/
    end
  end

  describe "figures" do
    defp figures, do: for(s <- Sessions.all(), fig <- s.figures, do: {s, fig})

    test "every figure of a session has a description of what it shows" do
      assert length(figures()) >= 18

      for {s, fig} <- figures() do
        about = FigureDescriptions.get(fig)
        assert about, "figure #{fig} (#{s.slug}) has no description"
        assert String.length(about.short) in 30..150, fig
        assert String.length(about.text) > 150, fig
      end

      assert FigureDescriptions.get("99.9") == nil
    end

    test "the page offers it as alt text and as readable text" do
      for {s, fig} <- figures() do
        {:ok, v, _} = live(conn(), "/learn/session/#{s.chapter}/#{s.slug}")
        html = v |> element("#figures-card") |> render() |> LazyHTML.from_fragment()
        about = FigureDescriptions.get(fig)
        assert [alt] = html |> LazyHTML.query("img") |> LazyHTML.attribute("alt")
        assert alt == "Book figure #{fig}: #{about.short}"
        assert html |> LazyHTML.query("details") |> LazyHTML.text() =~ about.text
      end
    end

    # Our own words, not the book's: no run of eight words from a caption.
    test "the descriptions do not repeat the captions" do
      runs = fn text ->
        ~r/[[:alnum:]]+/u
        |> Regex.scan(String.downcase(text))
        |> List.flatten()
        |> Enum.chunk_every(8, 1, :discard)
        |> MapSet.new()
      end

      captions =
        Application.app_dir(:workbench_web, "priv/static/book/figures/manifest.json")
        |> File.read!()
        |> Jason.decode!()
        |> inspect(limit: :infinity, printable_limit: :infinity)
        |> runs.()

      for {_, fig} <- figures(), about = FigureDescriptions.get(fig) do
        assert MapSet.disjoint?(runs.(about.short <> " " <> about.text), captions), fig
      end
    end
  end
end
