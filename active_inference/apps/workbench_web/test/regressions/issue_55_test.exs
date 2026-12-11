defmodule WorkbenchWeb.Regressions.Issue55Test do
  @moduledoc "#55: learning UI trusted client-controlled state (quiz_state, cookie, event params)."
  use WorkbenchWeb.ConnCase, async: true

  alias WorkbenchWeb.Book.{Chapters, Sessions}

  @moduletag issue: [55]

  defp session_with_quiz do
    Enum.find_value(Chapters.all(), fn ch ->
      Enum.find_value(Sessions.for_chapter(ch.num), fn s ->
        if s.quiz != [], do: {ch, s}
      end)
    end)
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "quiz_state is bounded by the quiz size no matter how many events arrive", %{conn: conn} do
    {ch, s} = session_with_quiz()
    {:ok, view, _} = live(conn, "/learn/session/#{ch.num}/#{s.slug}")

    n = length(s.quiz)

    # Out-of-range question indices are ignored outright.
    for i <- n..(n + 2_000),
        do: render_hook(view, "quiz_answer", %{"q" => "#{i}", "choice" => "0"})

    for i <- 1..50, do: render_hook(view, "quiz_answer", %{"q" => "0", "choice" => "#{1000 + i}"})

    assert map_size(assigns(view).quiz_state) == 0

    # Even a flood of in-range events can never exceed the quiz size.
    for i <- 1..2_000,
        do: render_hook(view, "quiz_answer", %{"q" => "#{rem(i, n)}", "choice" => "0"})

    assert map_size(assigns(view).quiz_state) <= n

    render_hook(view, "quiz_answer", %{"q" => "0", "choice" => "0"})
    assert assigns(view).quiz_state[0] == 0
  end

  test "malformed events do not crash the session/chapter/hub views", %{conn: conn} do
    {ch, s} = session_with_quiz()

    {:ok, view, _} = live(conn, "/learn/session/#{ch.num}/#{s.slug}")
    pid = view.pid

    for {ev, p} <- [
          {"quiz_answer", %{"q" => "abc", "choice" => "x"}},
          {"quiz_answer", %{"q" => %{"a" => 1}, "choice" => nil}},
          {"uber_open", %{}},
          {"set_path", %{"path" => "nonsense"}},
          {"totally_unknown", %{"x" => 1}}
        ] do
      _ = render_hook(view, ev, p)
    end

    assert Process.alive?(pid)

    {:ok, chap, _} = live(conn, "/learn/chapter/#{ch.num}")
    _ = render_hook(chap, "narrate_chapter", %{"num" => "not-a-number"})
    assert Process.alive?(chap.pid)

    {:ok, hub, _} = live(conn, "/learn")
    _ = render_hook(hub, "set_path", %{"path" => "bogus"})
    _ = render_hook(hub, "garbage", %{})
    assert Process.alive?(hub.pid)
  end

  describe "suite_progress cookie" do
    defp progress_page(conn, cookie_json) do
      conn
      |> put_req_header("cookie", "suite_progress=" <> URI.encode_www_form(cookie_json))
      |> live("/learn/progress")
    end

    test "a non-map-of-maps cookie no longer crashes /learn/progress", %{conn: conn} do
      {:ok, view, html} = progress_page(conn, ~s({"1":"x"}))
      assert html =~ "0 of"
      assert assigns(view).done == 0
    end

    test "ghost keys are not counted", %{conn: conn} do
      {ch, s} = session_with_quiz()

      cookie =
        Jason.encode!(%{
          "999" => %{"ghost" => %{"done" => true}},
          "#{ch.num}" => %{"not-a-session" => %{"done" => true}, s.slug => %{"done" => true}}
        })

      {:ok, view, _} = progress_page(conn, cookie)
      assert assigns(view).done == 1
    end

    test "a non-JSON cookie is ignored", %{conn: conn} do
      {:ok, view, _} = progress_page(conn, "not json at all")
      assert assigns(view).done == 0
    end
  end
end
