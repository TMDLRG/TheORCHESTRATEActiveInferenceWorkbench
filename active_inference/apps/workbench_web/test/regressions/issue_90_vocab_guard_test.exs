defmodule WorkbenchWeb.Regressions.Issue90Test do
  @moduledoc """
  #90: the action-vocabulary toggles could be driven to a vocabulary that bypassed
  the policy-space guard, and an over-budget configuration raised inside
  `handle_event`, killing the LiveView. The vocabulary is allowlisted to the four
  moves (never empty, never more than four), and an over-budget model now returns a
  flash instead of crashing the process.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [90]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  for path <- ["/world", "/run"] do
    test "#{path}: unknown / forged action atoms are ignored and the vocabulary stays <= 4" do
      {:ok, view, _} = live(build_conn(), unquote(path))

      for act <- ["kernel", "move_up", "6", "__struct__", String.duplicate("x", 500)] do
        render_hook(view, "toggle_action", %{"action" => act})
      end

      assert Process.alive?(view.pid)
      vocab = :sys.get_state(view.pid).socket.assigns.selected_action_vocabulary
      assert length(vocab) <= 4
      assert Enum.all?(vocab, &(&1 in [:move_north, :move_south, :move_east, :move_west]))
    end

    test "#{path}: the last remaining action cannot be toggled off (no empty vocabulary)" do
      {:ok, view, _} = live(build_conn(), unquote(path))

      for act <- ~w(move_north move_south move_east move_west) do
        render_hook(view, "toggle_action", %{"action" => act})
      end

      vocab = :sys.get_state(view.pid).socket.assigns.selected_action_vocabulary
      assert length(vocab) == 1
    end

    test "#{path}: an over-budget model flashes instead of killing the LiveView" do
      {:ok, view, _} = live(build_conn(), unquote(path))

      render_hook(view, "update_params", %{
        "horizon" => "10",
        "policy_depth" => "7",
        "preference_strength" => "4.0",
        "wall_hit_penalty" => "4.0",
        "episode_target" => "1"
      })

      ref = Process.monitor(view.pid)

      for world <- ["hierarchical_maze"] do
        render_hook(view, "select_world", %{"world" => world})
      end

      html = render_hook(view, "create_episode", %{})
      refute_receive {:DOWN, ^ref, :process, _, _}, 200
      assert Process.alive?(view.pid)
      assert is_binary(html)
      flash = :sys.get_state(view.pid).socket.assigns.flash
      assert flash["error"] =~ "too large"
    end
  end
end
