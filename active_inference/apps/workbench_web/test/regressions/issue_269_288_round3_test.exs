defmodule WorkbenchWeb.Regressions.Issue284Test do
  @moduledoc """
  Auditor round 3, web and runtime:
  #269 #270 #271 accessibility; #272 #284 pages that crashed; #273 #274 #275 agent
  lifecycle; #281 #285 #287 #288 Qwen and the API guard.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Instances, JidoInstance, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Components.MazeView
  alias WorkbenchWeb.Cookbook.Loader
  alias WorkbenchWeb.{Episode, Origin, RunOwners}
  alias WorkbenchWeb.Qwen.{Client, PageContext, SystemPrompt}
  alias WorldModels.{AgentRegistry, Event, EventLog, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [269, 270, 271, 272, 273, 274, 275, 281, 284, 285, 287, 288]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    n = System.unique_integer([:positive])
    %{id: "agent-r3-#{n}", owner: "owner-round-3-#{n}-abcdefgh"}
  end

  defp bundle do
    BundleBuilder.for_maze(
      width: 3,
      height: 3,
      start_idx: 3,
      goal_idx: 5,
      walls: [0, 1, 2, 6, 7, 8],
      blanket: Blanket.maze_default(),
      horizon: 2,
      policy_depth: 2
    )
  end

  defp start(id, opts \\ []) do
    {:ok, _, pid} =
      Runtime.start_tracked_agent(
        %{
          agent_id: id,
          bundle: bundle(),
          blanket: Blanket.maze_default(),
          goal_idx: 5,
          spec_id: "example-l1-hello-pomdp"
        },
        opts
      )

    on_exit(fn -> Runtime.stop_agent(id) end)
    pid
  end

  defp conn(owner), do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner})

  # Retry without sleeping until `fun` is truthy.
  defp eventually(fun) do
    Enum.find_value(1..200_000, fn _ -> fun.() || (:erlang.yield() && nil) end)
  end

  describe "#284" do
    test "a signal page renders any event data", %{id: id, owner: owner} do
      # Glass shows a signal only to the owner of its agent.
      :ok = RunOwners.claim_agent(id, owner)

      event =
        Event.new(%{
          type: "world.terminal",
          provenance: %{agent_id: id, trace_id: "t", span_id: "s"},
          data: %{
            t: 2,
            pos: {2, 1},
            pid: self(),
            list: [{1, 2}],
            bin: <<255>>,
            s: MapSet.new([1])
          }
        })

      :ok = EventLog.append(event)
      EventLog.Writer.flush()
      {:ok, _v, html} = live(conn(owner), "/glass/signal/#{event.id}")
      assert html =~ "world.terminal"
      assert html =~ "pos"
    end
  end

  describe "#269 #270 #271" do
    test "Labs announces the end of a run, not every step", %{owner: owner} do
      {:ok, v, _} = live(conn(owner), "/labs?recipe=pomdp-tiny-corridor")
      render_click(v, "create_episode", %{})
      render_click(v, "step", %{})
      render_async(v, 5_000)
      assert has_element?(v, "#labs-milestone[role=status]")

      refute v |> element("#labs-milestone") |> render() =~ "reached"

      for html <- v |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("[role=status]"),
          do: refute(LazyHTML.text(html) =~ "Steps:")
    end

    test "heatmap text is readable at every shade" do
      channel = fn c ->
        if c <= 0.04045, do: c / 12.92, else: :math.pow((c + 0.055) / 1.055, 2.4)
      end

      for i <- 0..100 do
        alpha = i / 100
        [r, g, b] = for c <- [52, 211, 153], do: channel.(c * alpha / 255)
        l = 0.2126 * r + 0.7152 * g + 0.0722 * b
        text = if MazeView.text_colour(alpha) == "#fff", do: 1.0, else: 0.0
        ratio = (max(l, text) + 0.05) / (min(l, text) + 0.05)
        assert ratio >= 4.5, "alpha #{alpha}: #{ratio}"
      end
    end

    test "the maze says where its open tiles are" do
      text = MazeView.describe_maze(Worlds.forked_paths(), {1, 1})
      assert text =~ "row 2, columns 2 to 6"
      assert text =~ "row 3, columns 2 and 6"
      assert text =~ "walls"
    end

    test "captions are looked for where a release keeps them" do
      assert String.starts_with?(
               WorkbenchWeb.Book.Captions.dir(),
               Application.app_dir(:workbench_web)
             )
    end
  end

  test "#272 a recipe with a malformed runtime field is refused, not rendered" do
    recipe = Loader.get("pomdp-tiny-corridor")

    for key <- ~w(agent_module bundle world horizon policy_depth lookahead preference_strength) do
      errors = recipe |> put_in(["runtime", key], %{"a" => 1}) |> Loader.display_errors()
      assert Enum.any?(errors, &(&1 =~ key)), key
    end

    assert Loader.display_errors(recipe) == []

    # `lookahead` is printed by the page whenever it is set: `{}` used to crash it.
    with_lookahead = Loader.get("dirichlet-learn-a-matrix")
    assert get_in(with_lookahead, ["runtime", "lookahead"]) == 30
    assert Loader.display_errors(with_lookahead) == []

    assert Loader.display_errors(put_in(with_lookahead, ["runtime", "lookahead"], %{})) == [
             "runtime.lookahead must be an integer"
           ]
  end

  describe "#273 #274 #275 lifecycle" do
    test "a read never undoes a Stop", %{id: id} do
      pid = start(id)

      for _ <- 1..40 do
        # A row with an outdated pid makes every read want to repair it.
        {:ok, _} = Instances.set_pid(id, spawn(fn -> :ok end))
        readers = for _ <- 1..4, do: Task.async(fn -> Instances.get(id) end)
        {:ok, %{state: :stopped}} = Instances.transition(id, :stopped, pid: nil)
        Task.await_many(readers)
        assert {:ok, %{state: :stopped, pid: nil}} = Instances.get(id)
        {:ok, _} = Instances.transition(id, :live, pid: pid)
      end
    end

    test "a pid that names another live process is not believed", %{id: id} do
      pid = start(id)
      {:ok, _} = Instances.set_pid(id, self())
      assert {:ok, %{pid: ^pid}} = Instances.get(id)
    end

    test "one row that changes meanwhile does not end the sweep", %{id: id} do
      for n <- 1..5 do
        {:ok, _} =
          Instances.create(agent_id: "#{id}-#{n}", spec_id: "x", source: :studio, pid: nil)
      end

      racer =
        Task.async(fn -> for n <- 1..5, do: Instances.transition("#{id}-#{n}", :archived) end)

      assert {:ok, _} = Instances.reconcile_orphans()
      Task.await(racer)

      for n <- 1..5 do
        assert {:ok, %{state: state}} = Instances.get("#{id}-#{n}")
        assert state in [:stopped, :archived]
      end
    end

    test "an episode does not leave a restarted agent behind", %{id: id} do
      maze = Worlds.tiny_open_goal()

      {:ok, ep} =
        Episode.start_detached(
          mode: :supervised,
          maze: maze,
          blanket: Blanket.maze_default(),
          bundle: bundle(),
          agent_id: id,
          max_steps: 5,
          goal_idx: 5
        )

      ref = Process.monitor(ep)
      Process.exit(Runtime.whereis(id), :kill)
      assert_receive {:DOWN, ^ref, :process, ^ep, _}, 5_000
      _ = DynamicSupervisor.count_children(JidoInstance.agent_supervisor_name())
      assert eventually(fn -> Runtime.whereis(id) == nil end)
    end

    test "stopping a busy agent by pid clears the live directory", %{id: id} do
      pid = start(id)
      _ = AgentRegistry.attach_live(id, "example-l1-hello-pomdp", pid)
      assert {:ok, _} = AgentRegistry.fetch_live(id)
      :sys.suspend(pid)
      Runtime.stop_agent(pid)
      assert :error == AgentRegistry.fetch_live(id)
    end

    test "Restart refuses a world that is gone", %{id: id, owner: owner} do
      start(id, world_id: :world_removed)
      RunOwners.claim_agent(id, owner)
      {:ok, _} = Runtime.stop_tracked(id)
      {:ok, v, _} = live(conn(owner), "/studio/agents/#{id}")
      html = render_click(v, "restart", %{})
      assert html =~ "world_removed"
      assert html =~ "no longer exists"
      assert {:ok, %{state: :stopped}} = Instances.get(id)
    end
  end

  describe "#281 the model server's key" do
    test "is sent with chat but not with the health probe, and a refusal is named" do
      {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(socket)
      me = self()

      spawn_link(fn ->
        for _ <- 1..2 do
          {:ok, s} = :gen_tcp.accept(socket)
          {:ok, request} = :gen_tcp.recv(s, 0)
          send(me, {:request, request})

          :gen_tcp.send(
            s,
            "HTTP/1.1 401 Unauthorized\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
          )

          :gen_tcp.close(s)
        end
      end)

      Application.put_env(:workbench_web, :qwen_api_key, "test-key-281")
      Application.put_env(:workbench_web, :qwen_port, port)

      on_exit(fn ->
        Application.delete_env(:workbench_web, :qwen_api_key)
        Application.delete_env(:workbench_web, :qwen_port)
      end)

      # 401 still counts as "running"; the probe itself carries no key (#327).
      assert Client.up?(port)
      assert_receive {:request, request}
      refute request =~ ~r/authorization/i

      assert {:error, :unauthorized} = Client.chat("s", "u", timeout: 2_000)
      assert_receive {:request, request}
      assert request =~ ~r/authorization: Bearer test-key-281/i
    end
  end

  test "#285 the request's Host is no proof of origin" do
    rebinding = %{build_conn() | host: "attacker.example", port: 80}
    refute Origin.request_origin_allowed?(rebinding, "http://attacker.example")
    port = Application.get_env(:workbench_web, WorkbenchWeb.Endpoint)[:http][:port]
    assert Origin.request_origin_allowed?(build_conn(), "http://localhost:#{port}")

    conn =
      "owner-285-0123456789abcdef"
      |> conn()
      |> Map.put(:host, "attacker.example")
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("origin", "http://attacker.example")
      |> post("/api/uber-help", ~s({"user_msg":"hi"}))

    assert conn.status == 403
  end

  describe "#287 #288" do
    test "/world tells Qwen the maze and this browser's run", %{owner: owner} do
      {:ok, v, _} = live(conn(owner), "/world")
      render_change(v, "select_world", %{"world" => "corridor_turns"})
      assert_push_event(v, "qwen:page", %{page_key: "corridor_turns", session_id: nil})

      render_click(v, "create_episode", %{})

      assert_push_event(v, "qwen:page", %{
        page_key: "corridor_turns",
        session_id: "session-world-" <> _
      })

      [sid] = RunOwners.session_ids_for(owner)
      # It ends with the page, so the "Running" chip does not offer it.
      assert WorkbenchWeb.ActiveRuns.list_for(owner) == []

      params = %{"page_type" => "world", "page_key" => "corridor_turns", "session_id" => sid}
      prompt = SystemPrompt.render(PageContext.build(params, owner_id: owner))
      assert prompt =~ "Corridor with Turns"
      assert prompt =~ "  #####"
      assert prompt =~ "LIVE EPISODE"

      refute SystemPrompt.render(PageContext.build(params, owner_id: "x" <> owner)) =~
               "LIVE EPISODE (real"

      render_click(v, "stop", %{})
      assert RunOwners.session_ids_for(owner) == []
    end

    test "a page without links is not asked for one from NAVIGATION" do
      prompt = SystemPrompt.render(PageContext.build(%{"page_type" => "unknown"}))
      refute prompt =~ "verbatim from the NAVIGATION block"
      refute prompt =~ "NAVIGATION FROM THIS PAGE"
      # Rule 1 too: no "closest NAVIGATION entry" when there is none.
      refute prompt =~ "NAVIGATION entry"
      assert prompt =~ "then point to the closest page of the ROUTE MAP."

      prompt = SystemPrompt.render(PageContext.build(%{"page_type" => "home"}))
      assert prompt =~ "verbatim from the NAVIGATION block"
      assert prompt =~ "NAVIGATION FROM THIS PAGE"
      assert prompt =~ "then point to the closest NAVIGATION entry."
    end
  end
end
