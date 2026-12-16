defmodule WorkbenchWeb.Regressions.WebRobustnessTest do
  @moduledoc """
  #95  unknown recipe silently ran the default L1 spec
  #109 a full `suite_progress` cookie overflowed the session cookie (500)
  #97  malformed client events crashed LiveViews; progress lacked a catch-all
  #69  meadow size change crashed Start; double Start leaked an episode
  #45  unbounded birdsong repetitions
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.ActiveRuns
  alias WorkbenchWeb.Book.{Chapters, Sessions}
  alias WorldModels.{EventLog.Setup, Seeds}

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [95, 97, 109, 69, 45]
  @owner "owner-wr-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp conn, do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => @owner})

  describe "#95 unknown recipe" do
    test "GET is a 404 and POST starts nothing" do
      before = ActiveRuns.count()

      assert get(conn(), "/studio/run_recipe", %{"recipe" => "definitely-not-a-recipe"}).status ==
               404

      c =
        conn()
        |> Plug.Conn.put_private(:plug_skip_csrf_protection, true)
        |> post("/studio/run_recipe", %{"recipe" => "definitely-not-a-recipe"})

      assert redirected_to(c) =~ "/cookbook"
      assert ActiveRuns.count() == before
      assert AgentPlane.Instances.list() == []
    end
  end

  describe "#109 suite_progress cookie" do
    defp full_progress do
      for ch <- Chapters.all(), into: %{} do
        {to_string(ch.num),
         for(
           s <- Sessions.for_chapter(ch.num),
           into: %{},
           do: {s.slug, %{"done" => true, "at" => "2025-01-01T00:00:00.000Z"}}
         )}
      end
    end

    test "an oversized or hostile cookie no longer 500s every page" do
      for value <- [
            String.duplicate("A", 6_000),
            URI.encode_www_form(String.duplicate("{", 3_000)),
            "%ZZ"
          ] do
        c = conn() |> put_req_cookie("suite_progress", value) |> get("/learn")
        assert c.status == 200
      end
    end

    test "full 39-session progress fits the session and renders on /learn/progress" do
      cookie = full_progress() |> Jason.encode!() |> URI.encode_www_form()
      c = conn() |> put_req_cookie("suite_progress", cookie)

      assert get(c, "/learn").status == 200
      {:ok, _view, html} = live(c, "/learn/progress")
      total = Sessions.count()
      assert html =~ "#{total} of #{total} sessions complete"
    end

    # The test above sends a cookie header, which has no size limit. The browser
    # drops a cookie over 4,096 bytes without an error, so these run the real
    # `app.js` writer against a cookie jar with that limit.
    @node System.find_executable("node")
    @browser_limit 4_096

    defp marks do
      for ch <- Chapters.all(), s <- Sessions.for_chapter(ch.num) do
        %{chapter: ch.num, session: s.slug, done: true}
      end
    end

    defp browser(cookie, marks) do
      harness = Path.expand("../js/progress_cookie_harness.mjs", __DIR__)
      input = Jason.encode!(%{cookie: cookie, marks: marks})

      {out, 0} = System.cmd(@node, [harness], env: [{"PROGRESS_INPUT", input}])
      Jason.decode!(out)
    end

    defp progress_page(cookie) do
      conn()
      |> put_req_header("cookie", "suite_progress=" <> cookie)
      |> live("/learn/progress")
    end

    defp assert_all_done(%{"cookie" => cookie, "synced" => synced}) do
      total = Sessions.count()
      all_done = "#{total} of #{total} sessions complete"
      assert byte_size("suite_progress") + byte_size(cookie) <= @browser_limit

      # A full page load reads the cookie on the server ...
      {:ok, view, html} = progress_page(cookie)
      assert html =~ all_done

      # ... and after live navigation the ProgressSync hook sends it.
      _ = render_hook(view, "clear_progress", %{})
      assert render_hook(view, "progress_sync", %{"progress" => synced}) =~ all_done
    end

    @tag skip: !@node && "node is not installed"
    test "the browser keeps every mark, up to 39 of 39" do
      assert_all_done(browser("", marks()))
    end

    @tag skip: !@node && "node is not installed"
    test "progress stored in the old format is kept and can be completed" do
      {earlier, [last]} = Enum.split(marks(), -1)

      # What an existing learner's browser holds: one session short, because
      # the old writer could not fit the last one.
      old =
        earlier
        |> Enum.group_by(&to_string(&1.chapter), & &1.session)
        |> Map.new(fn {ch, slugs} ->
          {ch, Map.new(slugs, &{&1, %{"done" => true, "at" => "2025-01-01T00:00:00.000Z"}})}
        end)
        |> Jason.encode!()
        |> URI.encode_www_form()

      assert byte_size("suite_progress") + byte_size(old) <= @browser_limit

      {:ok, _view, html} = progress_page(old)
      assert html =~ "#{length(earlier)} of #{Sessions.count()} sessions complete"

      assert_all_done(browser(old, [last]))
    end
  end

  describe "#97 malformed events" do
    test "world / equations / meadow / birdsong / progress ignore garbage" do
      {:ok, v, _} = live(conn(), "/world")

      for {ev, p} <- [
            {"select_world", %{"world" => "kernel"}},
            {"toggle_channel", %{"channel" => "zzz"}},
            {"toggle_action", %{"action" => "zzz"}},
            {"select_world", %{"world" => 5}}
          ] do
        _ = render_hook(v, ev, p)
      end

      assert Process.alive?(v.pid)

      {:ok, v, _} = live(conn(), "/equations")
      _ = render_hook(v, "filter", %{"type" => "zzz"})
      _ = render_hook(v, "nonsense", %{})
      assert Process.alive?(v.pid)

      {:ok, v, _} = live(conn(), "/labs/meadow")

      for {ev, p} <- [
            {"select_tier", %{"tier" => "zzz"}},
            {"select_token", %{"token" => "zzz"}},
            {"select_meadow", %{"id" => "zzz"}},
            {"place_bird", %{"col" => "x", "row" => "1"}},
            {"nonsense", %{}}
          ] do
        _ = render_hook(v, ev, p)
      end

      assert Process.alive?(v.pid)

      {:ok, v, _} = live(conn(), "/labs/birdsong-call-response")
      _ = render_hook(v, "load_demo", %{"motif" => "zzz"})
      _ = render_hook(v, "nonsense", %{})
      assert Process.alive?(v.pid)

      {:ok, v, _} = live(conn(), "/learn/progress")
      _ = render_hook(v, "nonsense", %{})
      assert Process.alive?(v.pid)
    end
  end

  describe "#69 meadow lifecycle" do
    defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

    test "switching to a smaller meadow drops out-of-grid birds; Start survives" do
      {:ok, v, _} = live(conn(), "/labs/meadow")
      big = Enum.find(WorldPlane.Meadows.all(), &(&1.width > 4))
      small = Enum.find(WorldPlane.Meadows.all(), &(&1.width <= 4))

      _ = render_hook(v, "select_meadow", %{"id" => Atom.to_string(big.id)})

      _ =
        render_hook(v, "place_bird", %{"col" => "#{big.width - 1}", "row" => "#{big.height - 1}"})

      assert length(assigns(v).placed) == 1

      _ = render_hook(v, "select_meadow", %{"id" => Atom.to_string(small.id)})
      assert assigns(v).placed == []
      _ = render_hook(v, "start", %{})
      assert Process.alive?(v.pid)
    end

    test "double Start boots one episode; Stop leaves nothing behind" do
      {:ok, v, _} = live(conn(), "/labs/meadow")
      _ = render_hook(v, "place_bird", %{"col" => "0", "row" => "0"})
      _ = render_hook(v, "start", %{})
      first = assigns(v).episode_pid
      assert is_pid(first)
      _ = render_hook(v, "start", %{})
      assert assigns(v).episode_pid == first

      meadow = assigns(v).meadow_pid
      _ = render_hook(v, "stop", %{})
      refute Process.alive?(first)
      refute Process.alive?(meadow)
    end
  end

  describe "#45 birdsong repetitions" do
    test "huge repetition counts are rejected before any loop runs" do
      {:ok, v, _} = live(conn(), "/labs/birdsong-call-response")

      for reps <- ["1000000000", "101"] do
        html =
          render_hook(v, "train_songbook", %{
            "motifs" => "a b",
            "target_motifs" => "c d",
            "repetitions" => reps
          })

        assert html =~ "from 1 to 100"
      end
    end

    test "an upload cannot be much larger than the longest legal clip" do
      {:ok, v, _} = live(conn(), "/labs/birdsong-call-response")
      wav = %{name: "big.wav", content: String.duplicate("a", 600_000), type: "audio/wav"}
      upload = file_input(v, "form[phx-submit=load_upload]", :birdsong, [wav])
      assert {:error, [[_, :too_large]]} = render_upload(upload, "big.wav")
    end
  end
end
