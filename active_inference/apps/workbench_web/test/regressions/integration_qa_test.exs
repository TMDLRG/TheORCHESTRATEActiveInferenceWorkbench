defmodule WorkbenchWeb.Regressions.IntegrationQaTest do
  @moduledoc """
  Defects found by driving the merged app in a real browser (2026-12-11). Each one
  needed several parts together, so no unit test had shown it.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.BundleBuilder
  alias SharedContracts.Blanket
  alias WorkbenchWeb.Episode
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    n = System.unique_integer([:positive])
    owner = "owner-qa-#{n}-abcdefghijkl"
    conn = build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner})
    %{conn: conn, owner: owner, id: "agent-qa-#{n}"}
  end

  defp put_env(key, value) do
    old = Application.fetch_env(:workbench_web, key)
    Application.put_env(:workbench_web, key, value)

    on_exit(fn ->
      case old do
        {:ok, v} -> Application.put_env(:workbench_web, key, v)
        :error -> Application.delete_env(:workbench_web, key)
      end
    end)
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "a finished Studio run can be reset and stopped", %{conn: conn} do
    {:ok, v, _} = live(conn, "/studio/new")
    render_click(v, "set_flow", %{"flow" => "recipe"})
    render_change(v, "select_recipe", %{"recipe" => "pomdp-tiny-corridor"})
    render_click(v, "start_from_recipe", %{})
    {path, _} = assert_redirect(v)
    {:ok, v, _} = live(conn, path)

    Enum.reduce_while(1..40, nil, fn _, _ ->
      render_click(v, "step", %{})
      render_async(v, 5_000)

      if has_element?(v, "button[phx-click=step][aria-disabled=true]"),
        do: {:halt, nil},
        else: {:cont, nil}
    end)

    assert has_element?(v, "button[phx-click=step][aria-disabled=true]")
    assert has_element?(v, "button[phx-click=stop_episode][aria-disabled=false]")
    v |> element("button[phx-click=reset]") |> render_click()
    assert render(v) =~ "Steps: 0"
    v |> element("button[phx-click=step]") |> render_click()
    assert render_async(v, 5_000) =~ ~r/Steps: [12]/

    # Opened again after the end, it offers the same.
    v |> element("button[phx-click=stop_episode]") |> render_click()
    assert has_element?(v, "button[phx-click=reset][aria-disabled=true]")
  end

  test "pages do not print a bare true or false", %{conn: conn} do
    for path <- ["/labs", "/world", "/labs/meadow", "/studio/new", "/builder/new"] do
      {:ok, _, html} = live(conn, path)
      refute html =~ ~r/>\s*(true|false)\s*</, path
    end

    {:ok, v, _} = live(conn, "/studio/new?recipe=pomdp-tiny-corridor")
    render_click(v, "start_from_recipe", %{})
    {path, _} = assert_redirect(v)
    {:ok, _, html} = live(conn, path)
    refute html =~ ~r/>\s*(true|false)\s*</
  end

  describe "a plan that takes too long" do
    defp episode(id, depth \\ 3) do
      maze = Worlds.hierarchical_maze()

      bundle =
        BundleBuilder.for_maze(
          width: maze.width,
          height: maze.height,
          start_idx: elem(maze.start, 1) * maze.width + elem(maze.start, 0),
          goal_idx: elem(maze.goal, 1) * maze.width + elem(maze.goal, 0),
          walls: [],
          blanket: Blanket.maze_default(),
          horizon: depth,
          policy_depth: depth
        )

      {:ok, pid} =
        Episode.start_link(
          maze: maze,
          blanket: Blanket.maze_default(),
          bundle: bundle,
          agent_id: id,
          max_steps: 5,
          goal_idx: 5
        )

      pid
    end

    test "is an error that leaves the episode as it was", %{id: id} do
      pid = episode(id)
      big = episode(id <> "-big", 4)
      put_env(:episode_step_budget_ms, 1)
      assert {:error, {:action_failed, why}} = Episode.step(pid)
      assert why =~ "did not finish"
      assert %{steps: 0} = Episode.inspect_state(pid)

      # The limit is the limit: a timed-out action used to be run a second time.
      put_env(:episode_step_budget_ms, 400)
      {us, {:error, {:action_failed, _}}} = :timer.tc(fn -> Episode.step(big) end)
      assert us < 1_500_000

      put_env(:episode_step_budget_ms, 28_000)
      assert {:ok, %{action: action}} = Episode.step(pid)
      assert action in Blanket.maze_default().action_vocabulary
    end

    test "is explained on the Labs page, which keeps the episode", %{conn: conn} do
      {:ok, v, _} = live(conn, "/labs?recipe=planning-horizon-depth")
      render_click(v, "create_episode", %{})
      put_env(:episode_step_budget_ms, 1)
      # Answered at once; the result follows.
      assert render_click(v, "step", %{}) =~ "Computing the step"
      assert render_async(v, 5_000) =~ "This step failed"
      assert has_element?(v, "button[phx-click=stop][aria-disabled=false]")
    end
  end

  test "stopping a Meadow in the middle of a step does not take the page down", %{conn: conn} do
    {:ok, v, _} = live(conn, "/labs/meadow")
    for c <- 0..3, do: render_click(v, "place_bird", %{"col" => "#{c}", "row" => "0"})
    render_click(v, "start", %{})
    %{episode_pid: episode, meadow_pid: meadow} = assigns(v)
    # Hold the episode so the step cannot finish: it is in flight when Stop is pressed,
    # whatever tier the page offers and however fast a step is (the page used to rely
    # on a slow Complex tier, which it no longer offers, issue #14).
    :ok = :sys.suspend(episode)
    render_click(v, "step", %{})
    assert %Task{pid: step} = assigns(v).step_task
    assert Process.alive?(step)

    page = Process.monitor(v.pid)
    episode_ref = Process.monitor(episode)
    render_click(v, "stop", %{})
    assert_receive {:DOWN, ^episode_ref, :process, ^episode, _}, 2_000
    refute Process.alive?(meadow)
    refute Process.alive?(step)
    refute_receive {:DOWN, ^page, :process, _, _}, 200
    assert render(v) =~ "Meadow"
  end

  test "a Labs or /world agent is not 'live' after its run", %{conn: conn} do
    for path <- ["/labs?recipe=pomdp-tiny-corridor", "/world"] do
      {:ok, v, _} = live(conn, path)
      render_click(v, "create_episode", %{})
      id = assigns(v).agent_id
      assert {:ok, _} = AgentRegistry.fetch_live(id)
      render_click(v, "stop", %{})
      assert AgentRegistry.fetch_live(id) == :error, path
    end
  end

  describe "a voice service with a token" do
    setup do
      {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(socket)
      me = self()

      spawn_link(fn ->
        for _ <- Stream.cycle([1]) do
          {:ok, s} = :gen_tcp.accept(socket)
          {:ok, request} = :gen_tcp.recv(s, 0)
          send(me, {:request, request})
          :gen_tcp.send(s, "HTTP/1.1 200 OK\r\ncontent-length: 2\r\nconnection: close\r\n\r\n[]")
          :gen_tcp.close(s)
        end
      end)

      put_env(:voice_http_port, port)
    end

    test "gets the token, and none when there is none", %{conn: conn} do
      old = System.get_env("VOICE_API_TOKEN")
      System.put_env("VOICE_API_TOKEN", "qa-voice-token")

      on_exit(fn ->
        if old,
          do: System.put_env("VOICE_API_TOKEN", old),
          else: System.delete_env("VOICE_API_TOKEN")
      end)

      reply = get(conn, "/speech/voices")
      assert reply.status == 200
      assert Plug.Conn.get_resp_header(reply, "cache-control") == ["private, max-age=300"]
      assert_receive {:request, request}
      assert request =~ ~r/authorization: Bearer qa-voice-token/i

      conn
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> post("/speech/speak", ~s({"text":"hi"}))

      assert_receive {:request, request}
      assert request =~ ~r/authorization: Bearer qa-voice-token/i

      System.delete_env("VOICE_API_TOKEN")
      get(conn, "/speech/voices")
      assert_receive {:request, request}
      refute request =~ ~r/authorization/i
    end
  end
end
