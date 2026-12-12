defmodule WorkbenchWeb.Regressions.Issue29LeftoversTest do
  @moduledoc """
  #29  the remaining small runtime defects (items 3, 4, 7, 13, 14).
  #154 a beam width of zero or less emptied or inverted the search.
  """
  use WorldModels.MnesiaCase, async: false

  alias AgentPlane.{BundleBuilder, Instances, Runtime}
  alias SharedContracts.Blanket
  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.{AgentRegistry, Seeds, Spec}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [29, 154]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    maze = Worlds.tiny_open_goal()

    bundle =
      BundleBuilder.for_maze(
        width: maze.width,
        height: maze.height,
        start_idx: 3,
        goal_idx: 5,
        walls: [],
        blanket: Blanket.maze_default(),
        horizon: 2,
        policy_depth: 2
      )

    %{maze: maze, bundle: bundle, id: "agent-29-#{System.unique_integer([:positive])}"}
  end

  defp start(id, bundle) do
    {:ok, _, _} =
      Runtime.start_tracked_agent(%{
        agent_id: id,
        bundle: bundle,
        blanket: Blanket.maze_default(),
        goal_idx: 5
      })

    on_exit(fn -> Runtime.stop_agent(id) end)
  end

  test "item 3: the hash is 256 bits and cannot be claimed" do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
    assert byte_size(spec.hash) == 64
    assert Spec.new(spec |> Map.from_struct() |> Map.put(:hash, "deadbeef")).hash == spec.hash

    {:ok, stored} = AgentRegistry.register_spec(%{spec | id: "claimed", hash: "deadbeef"})
    assert stored.hash == spec.hash
  end

  test "item 4: Act before Plan is an error, not a success", %{id: id, bundle: bundle} do
    start(id, bundle)
    assert {:error, %Jido.Error.ExecutionError{}} = Runtime.act(id)
  end

  test "item 13: compiling twice gives the same bundle", %{maze: maze} do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
    {:ok, one, _} = SpecCompiler.compile(spec, maze)
    {:ok, two, _} = SpecCompiler.compile(spec, maze)
    assert one == two
    {:ok, other, _} = SpecCompiler.compile(spec, Worlds.corridor_turns())
    refute other.bundle_id == one.bundle_id
  end

  test "item 14: Stop does not take an agent out of the trash", %{id: id, bundle: bundle} do
    start(id, bundle)
    {:ok, _} = Runtime.trash(id)
    assert {:ok, %{state: :trashed}} = Runtime.stop_tracked(id)
    assert {:ok, %{state: :trashed}} = Instances.get(id)
    assert {:ok, %{state: :stopped}} = Runtime.restore(id)
  end

  test "item 14: renaming keeps the rest of the row", %{id: id, bundle: bundle} do
    start(id, bundle)
    {:ok, _} = Runtime.archive(id)
    assert {:ok, %{state: :archived, name: "x", pid: nil}} = Instances.rename(id, "x")
    assert {:error, :not_found} = Instances.rename("nobody", "x")
  end

  test "#154 a beam on the canvas is at least one policy wide", %{maze: maze} do
    {:ok, spec} = AgentRegistry.fetch_spec("example-l3-sophisticated-planner")

    for width <- [0, -1, -100] do
      nodes =
        for n <- spec.topology.nodes do
          if n.type == "sophisticated_planner",
            do: %{n | params: Map.put(n.params, "beam_width", width)},
            else: n
        end

      spec = %{spec | topology: %{spec.topology | nodes: nodes}}
      {:ok, _, opts} = SpecCompiler.compile(spec, maze)
      assert SpecCompiler.episode_opts(opts)[:planner_params].beam_width == 1
    end
  end
end
