defmodule WorkbenchWeb.Regressions.L5TwoLevelStartPathsTest do
  @moduledoc """
  Every page that starts a saved spec gives the two-level L5 agent a blanket with the
  maze's `:region` channel (`docs/decisions/l5-two-level-model.md`, section 2, "Region
  channel": "added only for a two-level spec, on every start path").

  The agent's blanket used to come from `SpecCompiler.blanket/2`, which does not know the
  maze: the world would then never report the region, and the first observation would
  fail. Labs and Studio are driven here; all five start paths are checked in the source.

  The runs here use `corridor_turns`, take one step, and assert nothing about arrival
  (section 3, "No preview of the experiment").
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.Runtime
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds
  alias WorldModels.Spec.TwoLevelRelease

  @endpoint WorkbenchWeb.Endpoint
  @moduletag timeout: 300_000
  @moduletag :capture_log
  @l5 "example-l5-hierarchical-composition"
  @owner "owner-l5-0123456789abcdef"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  # The two-level tests need the release switch at :two_level; at :design_only they are
  # skipped (and reported as skipped), not silently passed.
  @two_level_only if TwoLevelRelease.two_level?(),
                    do: false,
                    else: "WorldModels.Spec.TwoLevelRelease is at :design_only"

  defp conn, do: Plug.Test.init_test_session(build_conn(), %{"owner_id" => @owner})
  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  test "all five start paths take the agent's blanket from agent_blanket/3, which knows the maze" do
    lib = Path.expand("../../lib/workbench_web", __DIR__)

    for file <- [
          "live/labs_live/run.ex",
          "live/builder_live/compose.ex",
          "live/studio_live/agent.ex",
          "live/studio_live/new.ex",
          "studio_controller.ex"
        ] do
      source = File.read!(Path.join(lib, file))
      assert source =~ "SpecCompiler.agent_blanket(spec, maze)", file
      refute source =~ "SpecCompiler.blanket(", file
    end
  end

  @tag skip: @two_level_only
  test "Labs starts the L5 example with the region channel and plans two levels" do
    {:ok, view, html} = live(conn(), "/labs?spec_id=#{@l5}&world=corridor_turns")
    assert html =~ "Example — L5 Hierarchical (one agent, two levels)"
    assert assigns(view).compile_preview.planner == :hierarchical

    render_click(view, "create_episode", %{})
    pid = assigns(view).episode_pid
    state = :sys.get_state(pid)

    assert :region in state.agent.state.blanket.observation_channels
    assert state.planner_mode == :hierarchical
    assert {:ok, entry} = Episode.step(pid)
    assert entry.obs.channels.region == 0
    assert entry.upper.ran?
    Episode.stop(pid)
  end

  @tag skip: @two_level_only
  test "Studio starts the L5 example as a tracked agent, attached, with the region channel" do
    {:ok, view, _} = live(conn(), "/studio/new")
    render_click(view, "set_flow", %{"flow" => "spec"})
    render_change(view, "select_spec", %{"spec_id" => @l5})
    render_change(view, "select_world", %{"world_id" => "corridor_turns"})
    render_click(view, "start_from_spec", %{})
    {path, _flash} = assert_redirect(view)
    session = path |> String.split("/") |> List.last()

    %{agent: %{agent_id: agent_id}} = Episode.inspect_state(session)
    on_exit(fn -> Runtime.stop_agent(agent_id) end)

    {:ok, server} = Runtime.state(agent_id)
    assert :region in server.agent.state.blanket.observation_channels
    assert {:ok, entry} = Episode.step(session)
    assert entry.upper.ran?
    Episode.stop(session)
  end

  @tag skip: @two_level_only
  test "Labs says in a sentence why the L5 example cannot run in the cue maze" do
    {:ok, view, html} = live(conn(), "/labs?spec_id=#{@l5}&world=cue_t_maze")
    assert html =~ "A two-level model cannot run in a maze with a hidden context"
    assert assigns(view).compile_preview.status == :error
  end
end
