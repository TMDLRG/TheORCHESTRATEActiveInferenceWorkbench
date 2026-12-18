defmodule WorkbenchWeb.Regressions.Issue42Test do
  @moduledoc "#42: unauthenticated /world policy_depth must not allow exponential enumeration."
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.BundleBuilder
  alias WorkbenchWeb.Params
  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [42]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  test "Params.clamp_int clamps and tolerates garbage" do
    assert Params.clamp_int("1000000", 3, 1, 7) == 7
    assert Params.clamp_int("-5", 3, 1, 7) == 1
    assert Params.clamp_int("banana", 3, 1, 7) == 3
    assert Params.clamp_int(nil, 3, 1, 7) == 3
    assert Params.clamp_int(4, 3, 1, 7) == 4
  end

  test "/world update_params clamps an absurd policy_depth/horizon server-side" do
    {:ok, view, _} = live(build_conn(), "/world")

    html =
      render_hook(view, "update_params", %{
        "horizon" => "99999",
        "policy_depth" => "1000000",
        "preference_strength" => "4.0",
        "wall_hit_penalty" => "4.0",
        "episode_target" => "1"
      })

    # The depth input is re-rendered with the clamped value, never the attacker's.
    refute html =~ ~s(value="1000000")
    refute html =~ ~s(value="99999")
    assert html =~ ~s(name="policy_depth" value="7")
    assert html =~ ~s(name="horizon" value="10")
  end

  test "BundleBuilder refuses an exponential policy space instead of allocating it" do
    actions = [:move_north, :move_south, :move_east, :move_west]

    assert_raise ArgumentError, ~r/exceeds the maximum/, fn ->
      BundleBuilder.enumerate_policies(actions, 1_000_000)
    end

    assert_raise ArgumentError, ~r/exceeds the maximum/, fn ->
      BundleBuilder.enumerate_policies(actions, 10)
    end

    # 4^7 = 16,384 policies fit the policy cap, so the enumerator still returns them.
    assert length(BundleBuilder.enumerate_policies(actions, 7)) == 16_384

    # That does not make depth 7 a setting the page may plan with at any horizon. At
    # horizon 10, which /world also accepts, one decision took 20 to 31 s (#91): the
    # maze builder refuses it, and builds depth 7 on the 3x3 maze up to horizon 3.
    maze = fn horizon ->
      BundleBuilder.for_maze(
        width: 3,
        height: 3,
        start_idx: 0,
        goal_idx: 8,
        walls: [],
        blanket: %{action_vocabulary: actions},
        horizon: horizon,
        policy_depth: 7
      )
    end

    assert_raise ArgumentError, ~r/planning work for 16384 policies x horizon 10/, fn ->
      maze.(10)
    end

    assert length(maze.(3).policies) == 16_384
  end
end
