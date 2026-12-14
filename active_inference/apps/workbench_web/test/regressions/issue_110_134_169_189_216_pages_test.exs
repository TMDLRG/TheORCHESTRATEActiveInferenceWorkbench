defmodule WorkbenchWeb.Regressions.Issue134Test do
  @moduledoc """
  #110 lab references resolved to nothing; the progress page showed a stale count.
  #134 the tutorial described Builder controls that did not exist.
  #169 the Builder could not be used without a mouse.
  #170/#217 Labs, session and layout: no names, colour-only state, no flash.
  #189 /world: extreme numbers crashed Create, Step counted finished runs again.
  #216/#222 Studio New: unnamed pickers, silent errors, unattachable agents.
  #223/#225 client values of the wrong type crashed the page.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.GuideLive.Tutorial
  alias WorkbenchWeb.LearningCatalog
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [110, 134, 169, 170, 189, 216, 217, 222, 223, 225]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  describe "#110" do
    test "every lab reference is a real equation or example" do
      for lab <- LearningCatalog.labs() do
        assert lab.equations != []
        for id <- lab.equations, do: assert(ActiveInferenceCore.Equations.fetch(id), id)

        for slug <- lab.examples do
          assert {:ok, _, _} = live(build_conn(), "/guide/examples/#{slug}")
        end
      end
    end

    test "the progress page takes the browser's current progress" do
      {:ok, v, _} = live(build_conn(), "/learn/progress")
      assert has_element?(v, "#progress-grid[phx-hook=ProgressSync]")
      s = hd(WorkbenchWeb.Book.Sessions.for_chapter(1))
      before = render(v)

      html =
        render_hook(v, "progress_sync", %{"progress" => %{"1" => %{s.slug => %{"done" => true}}}})

      refute html == before
      render_hook(v, "progress_sync", %{"progress" => "junk"})
      assert Process.alive?(v.pid)
    end
  end

  describe "#134 #169" do
    test "following the tutorial with buttons only gives a running agent" do
      {:ok, v, _} = live(build_conn(), "/builder/new")

      blocks = Tutorial.wires() |> Enum.flat_map(fn {a, _, b, _} -> [a, b] end) |> Enum.uniq()

      for type <- blocks do
        v |> element("button[phx-click=add_node][phx-value-type=#{type}]") |> render_click()
      end

      ids =
        for type <- blocks, into: %{} do
          [id] =
            Regex.run(~r/phx-value-id="([^"]+)"[^>]*aria-label="Edit #{type}"/s, render(v),
              capture: :all_but_first
            )

          {type, id}
        end

      for {from, out, to, input} <- Tutorial.wires() do
        v
        |> form("#connect-blocks", %{
          "from" => "#{ids[from]}|#{out}",
          "to" => "#{ids[to]}|#{input}"
        })
        |> render_submit()
      end

      assert render(v) =~ "topology ok"
      v |> element("button", "Save") |> render_click()
      v |> element("button", "Instantiate") |> render_click()
      {path, _flash} = assert_redirect(v)
      assert path =~ "/glass/agent/agent-builder-"
    end

    test "a wire can be removed and bad wires are ignored" do
      {:ok, v, _} = live(build_conn(), "/builder/example-l1-hello-pomdp")
      n = fn -> length(Regex.scan(~r/phx-click="delete_edge"/, render(v))) end
      wires = n.()
      render_click(v, "delete_edge", %{"index" => "0"})
      assert n.() == wires - 1
      render_click(v, "delete_edge", %{"index" => "99"})
      render_click(v, "add_edge", %{"from" => %{}, "to" => "x|y"})
      assert n.() == wires - 1
    end

    test "every inspector field has a label" do
      {:ok, v, _} = live(build_conn(), "/builder/example-l1-hello-pomdp")

      [id] =
        Regex.run(~r/phx-click="select_node" phx-value-id="([^"]+)"/, render(v),
          capture: :all_but_first
        )

      html = render_click(v, "select_node", %{"id" => id})
      labels = Regex.scan(~r/<label for="(param-[^"]+)"/, html, capture: :all_but_first)
      assert labels != []
      for [l] <- labels, do: assert(html =~ ~s(id="#{l}"))
    end

    test "each step renders and names no missing control" do
      {:ok, v, _} = live(build_conn(), "/guide/build-your-first")

      for n <- 1..6 do
        html = render_click(v, "goto", %{"step" => to_string(n)})
        assert html =~ "Step #{n}"
        refute html =~ "top-left"
        refute html =~ "randomize"
      end
    end
  end

  test "#223 #225 values of any type are ignored, not crashes" do
    for {path, event, params} <- [
          {"/guide/build-your-first", "goto", %{"step" => %{"a" => 1}}},
          {"/guide/build-your-first", "goto", %{"step" => [1]}},
          {"/cookbook", "filter_level", %{"level" => %{"a" => 1}}},
          {"/cookbook", "filter_tag", %{"tag" => ["x"]}},
          {"/learn/session/1/#{hd(WorkbenchWeb.Book.Sessions.for_chapter(1)).slug}", "open_lab",
           %{"slug" => %{}, "beat" => []}},
          {"/learn/session/1/#{hd(WorkbenchWeb.Book.Sessions.for_chapter(1)).slug}", "open_lab",
           %{"slug" => "../../etc", "beat" => "1"}}
        ] do
      {:ok, v, _} = live(build_conn(), path)
      html = render_hook(v, event, params)
      assert is_binary(html)
      assert Process.alive?(v.pid)
    end
  end

  describe "#189 /world" do
    defp settings(extra) do
      Map.merge(%{"preference_strength" => "4.0", "wall_hit_penalty" => "4.0"}, extra)
    end

    test "extreme numbers do not crash Create or leave a spec behind" do
      {:ok, v, _} = live(build_conn(), "/world")

      render_change(
        v,
        "update_params",
        settings(%{"preference_strength" => "1.7e308", "wall_hit_penalty" => "-1.7e308"})
      )

      render_click(v, "create_episode", %{})
      assert Process.alive?(v.pid)
      assert has_element?(v, "button[phx-click=step][aria-disabled=false]")
    end

    test "the spec id is its content, penalty included" do
      ids = fn ->
        for s <- AgentRegistry.list_specs(), String.starts_with?(s.id, "spec-world-"), do: s.id
      end

      create = fn penalty ->
        {:ok, v, _} = live(build_conn(), "/world")
        render_change(v, "update_params", settings(%{"wall_hit_penalty" => penalty}))
        render_click(v, "create_episode", %{})
      end

      create.("4.0")
      create.("4.0")
      assert length(ids.()) == 1
      create.("9.0")
      assert length(ids.()) == 2
    end

    test "Step after the end does nothing" do
      {:ok, v, _} = live(build_conn(), "/world")
      render_click(v, "create_episode", %{})

      Enum.reduce_while(1..80, nil, fn _, _ ->
        render_click(v, "step", %{})
        render_async(v, 5_000)

        if has_element?(v, "button[phx-click=step][aria-disabled=true]"),
          do: {:halt, nil},
          else: {:cont, nil}
      end)

      assert has_element?(v, "button[phx-click=step][aria-disabled=true]")
      html = render(v)
      render_click(v, "step", %{})
      assert render(v) == html
    end
  end

  describe "#216 #222 Studio New" do
    test "each flow names its pickers and the flow itself" do
      {:ok, v, _} = live(build_conn(), "/studio/new")

      for {flow, picker} <- [{"spec", "studio-spec"}, {"recipe", "studio-recipe"}] do
        render_click(v, "set_flow", %{"flow" => flow})
        assert has_element?(v, "button[phx-value-flow=#{flow}][aria-pressed=true]")
        assert has_element?(v, "label[for=#{picker}]")
        assert has_element?(v, "select##{picker}")
        assert has_element?(v, "label[for=studio-world]")
      end
    end

    test "errors are announced and cleared by the next choice" do
      {:ok, v, _} = live(build_conn(), "/studio/new")
      render_click(v, "start_attach", %{})
      assert has_element?(v, "#studio-new-error[role=alert]", "Pick an agent")
      render_change(v, "select_world", %{"world_id" => "corridor_turns"})
      refute has_element?(v, "#studio-new-error", "Pick an agent")
    end

    test "a stopped agent is not attachable" do
      owner = "owner-studio-222-abcdefgh"
      conn = fn -> build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner}) end

      {:ok, v, _} = live(conn.(), "/builder/example-l1-hello-pomdp")
      render_click(v, "instantiate", %{})
      {"/glass/agent/" <> id, _} = assert_redirect(v)

      {:ok, v, _} = live(conn.(), "/studio/new")
      assert has_element?(v, "#studio-agent option[value='#{id}']")

      {:ok, _} = AgentPlane.Runtime.stop_tracked(id)
      {:ok, v, _} = live(conn.(), "/studio/new?agent=#{id}")
      refute has_element?(v, "#studio-agent option[value='#{id}']")
      assert has_element?(v, "#studio-new-error", "not running")
    end
  end

  describe "#170 #217" do
    test "the layout has a skip link, a named dialog, breakpoints and flash messages" do
      html = build_conn() |> get("/learn") |> html_response(200)
      assert html =~ ~s(href="#main")
      assert html =~ ~s(aria-labelledby="uber-help-title")
      assert html =~ "@media (max-width"

      slug = hd(WorkbenchWeb.Book.Sessions.for_chapter(1)).slug
      {:ok, v, _} = live(build_conn(), "/learn/session/1/#{slug}")
      render_click(v, "mark_complete", %{})
      assert has_element?(v, "#flash-info[role=status]", "marked complete")
    end

    test "Labs pickers are named" do
      {:ok, v, _} = live(build_conn(), "/labs")
      assert has_element?(v, "label[for=labs-spec]")
      assert has_element?(v, "label[for=labs-world]")
    end

    test "session: path, quiz result and concepts do not rely on colour or hover" do
      {ch, s} =
        Enum.find_value(WorkbenchWeb.Book.Chapters.all(), fn ch ->
          s = Enum.find(WorkbenchWeb.Book.Sessions.for_chapter(ch.num), &(&1.quiz != []))
          s && {ch, s}
        end)

      {:ok, v, _} = live(build_conn(), "/learn/session/#{ch.num}/#{s.slug}")
      render_click(v, "set_path", %{"path" => "derivation"})
      assert has_element?(v, "button[phx-value-path=derivation][aria-pressed=true]")
      assert has_element?(v, "#session-narration[role=status]")

      q = hd(s.quiz)
      wrong = Enum.find(0..(length(q.choices) - 1), &(&1 != q.a))

      html = render_click(v, "quiz_answer", %{"q" => "0", "choice" => to_string(wrong)})
      assert html =~ "Incorrect."
    end
  end
end
