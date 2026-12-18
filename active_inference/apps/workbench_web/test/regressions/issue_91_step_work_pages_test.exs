defmodule WorkbenchWeb.Regressions.Issue91StepWorkPagesTest do
  @moduledoc """
  #91 leftover: the planning guard bounded memory, not time. `/world` accepted 4 actions
  at depth 7 and horizon 10 on the 3x3 maze (16,384 policies), and one decision then took
  20 to 31 s. The maze builder now refuses it
  (`AgentPlane.BundleBuilder.check_step_work!/4`); this file checks what a visitor sees
  on `/world`, and what the spec compiler that the Builder, Labs and Studio share
  returns. Nothing here asserts a wall-clock time.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{SpecCompiler, SpecErrors}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Seeds
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [91]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  defp set_params(view, horizon, depth) do
    render_hook(view, "update_params", %{
      "horizon" => Integer.to_string(horizon),
      "policy_depth" => Integer.to_string(depth),
      "lookahead" => "30",
      "preference_strength" => "4.0",
      "wall_hit_penalty" => "4.0",
      "episode_target" => "1"
    })
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  for path <- ["/world", "/run"] do
    test "#{path}: depth 7 at horizon 10 is refused with what to lower, and the page lives" do
      {:ok, view, _} = live(build_conn(), unquote(path))

      # The page still offers both values (its own limits are 7 and 10).
      html = set_params(view, 10, 7)
      assert html =~ ~s(name="policy_depth" value="7")
      assert html =~ ~s(name="horizon" value="10")

      html = render_hook(view, "create_episode", %{})

      assert Process.alive?(view.pid)
      flash = assigns(view).flash["error"]
      assert flash =~ "planning work for 16384 policies x horizon 10 on 9 states"
      assert flash =~ "Lower policy_depth to 6 or less, or horizon to 3 or less"
      # The visitor is shown it, and no agent or world was started.
      assert html =~ "planning work for 16384 policies"
      assert assigns(view).episode_pid == nil

      # Following the advice works on the same page.
      set_params(view, 3, 7)
      render_hook(view, "create_episode", %{})
      assert is_pid(assigns(view).episode_pid)
    end
  end

  test "/world: the largest depth at horizon 10 still creates an agent and a world" do
    {:ok, view, _} = live(build_conn(), "/world")

    set_params(view, 10, 6)
    render_hook(view, "create_episode", %{})

    assert assigns(view).flash["error"] == nil
    assert is_pid(assigns(view).episode_pid)
    assert length(assigns(view).summary.agent.policies) == 4096
  end

  describe "the spec compiler (Builder, Labs, Studio)" do
    test "a spec saved with depth 7 and horizon 10 is a compile error with the same sentence" do
      spec = Seeds.Examples.fetch("example-l1-hello-pomdp")

      heavy = %{
        spec
        | bundle_params: Map.merge(spec.bundle_params, %{horizon: 10, policy_depth: 7})
      }

      assert {:error, {:invalid_params, message} = reason} =
               SpecCompiler.compile(heavy, Worlds.tiny_open_goal())

      assert message =~ "planning work for 16384 policies x horizon 10 on 9 states"
      # What the pages print for it.
      assert SpecErrors.text(reason) == message

      # The same spec at the horizon the message names compiles.
      lighter = %{
        spec
        | bundle_params: Map.merge(spec.bundle_params, %{horizon: 3, policy_depth: 7})
      }

      assert {:ok, bundle, _} = SpecCompiler.compile(lighter, Worlds.tiny_open_goal())
      assert length(bundle.policies) == 16_384
    end

    test "the two-level L5 agent builds its lower level through the same check" do
      spec = Seeds.Examples.fetch("example-l5-hierarchical-composition")
      assert SpecCompiler.two_level?(spec)

      assert {:error, {:invalid_params, message}} =
               SpecCompiler.compile(spec, Worlds.tiny_open_goal(), horizon: 10, policy_depth: 7)

      assert message =~ "planning work for 16384 policies"

      assert {:ok, bundle, opts} = SpecCompiler.compile(spec, Worlds.hierarchical_maze())
      assert opts[:planner] == :hierarchical
      assert length(bundle.policies) == 64
    end

    test "every example spec still compiles on every maze it compiled on" do
      for id <- Seeds.Examples.ids(), maze <- Worlds.all() do
        spec = Seeds.Examples.fetch(id)

        case {id, maze.id} do
          # Refused before and now, for a reason that is not size.
          {"example-l5-hierarchical-composition", :cue_t_maze} ->
            assert {:error, {:two_level_unsupported, :cue_maze}} =
                     SpecCompiler.compile(spec, maze)

          _ ->
            assert {:ok, _bundle, _opts} = SpecCompiler.compile(spec, maze),
                   "#{id} on #{maze.id}"
        end
      end
    end

    test "the heaviest example, L2 on the 11x11 maze, is the one the budget was set by" do
      spec = Seeds.Examples.fetch("example-l2-epistemic-explorer")
      maze = Worlds.hierarchical_maze()
      assert {:ok, bundle, _} = SpecCompiler.compile(spec, maze)
      assert {length(bundle.policies), bundle.horizon, bundle.dims.n_states} == {1024, 5, 121}

      # One horizon step more, as a visitor could set it in the Builder, is refused.
      longer = %{spec | bundle_params: Map.put(spec.bundle_params, :horizon, 6)}
      assert {:error, {:invalid_params, message}} = SpecCompiler.compile(longer, maze)
      assert message =~ "Lower policy_depth to 4 or less, or horizon to 5 or less"
    end
  end
end
