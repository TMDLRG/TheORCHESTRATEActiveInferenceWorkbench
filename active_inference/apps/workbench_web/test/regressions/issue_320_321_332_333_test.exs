defmodule WorkbenchWeb.Regressions.Issue320Test do
  @moduledoc """
  #320 a world that returned an error, or had no `current_observation/1`, crashed the run.
  #321 attach refused agents whose blanket leaves out a wall channel; the frog pond's cue
       was the same on every tile.
  #332 "Attach" always chose the smallest maze, whatever the agent was built for.
  #333 invalid UTF-8 keys crashed a Glass page; Back left the Builder on the other spec;
       Studio ran specs the Builder refuses, and stopped attached runs after 36 steps.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AgentPlane.{BundleBuilder, Instances, Runtime}
  alias SharedContracts.{ActionPacket, Blanket, ObservationPacket}
  alias WorkbenchWeb.{Episode, RunOwners, SpecCompiler}
  alias WorldModels.{AgentRegistry, Event, EventLog, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: [320, 321, 332, 333]

  # A contract-conforming world: 9 states, and it can be told how to answer a step.
  defmodule MoodyWorld do
    @moduledoc false
    @behaviour WorldPlane.WorldBehaviour
    use Agent

    def id, do: :moody_world
    def name, do: "Moody"
    def blanket, do: Blanket.maze_default()
    def dims, do: %{n_obs: 640, n_states: 9}
    def boot(_), do: Agent.start_link(fn -> 0 end)
    def terminal?(_), do: false
    def reset(pid), do: Agent.update(pid, fn _ -> 0 end)
    def stop(pid), do: Agent.stop(pid)

    def current_observation(pid), do: packet(Agent.get(pid, & &1))

    def step(pid, %ActionPacket{}) do
      case Application.get_env(:workbench_web, :moody_world, :ok) do
        :ok -> {:ok, packet(Agent.get_and_update(pid, &{&1 + 1, &1 + 1}))}
        :raise -> raise "a bug in the world"
        answer -> answer
      end
    end

    defp packet(t) do
      channels = %{
        wall_north: :wall,
        wall_south: :wall,
        wall_east: :open,
        wall_west: :wall,
        goal_cue: :east,
        tile: :start,
        wall_hit: :clear
      }

      ObservationPacket.new(%{
        t: t,
        channels: channels,
        world_run_id: "moody",
        terminal?: false,
        blanket: blanket()
      })
    end
  end

  defmodule BlindWorld do
    @moduledoc false
    @behaviour WorldPlane.WorldBehaviour
    use Agent
    def id, do: :blind_world
    def name, do: "Blind"
    def blanket, do: Blanket.maze_default()
    def dims, do: %{n_obs: 640, n_states: 9}
    def boot(_), do: Agent.start_link(fn -> 0 end)
    def step(_, _), do: {:error, :unused}
    def terminal?(_), do: false
    def reset(_), do: :ok
    def stop(pid), do: Agent.stop(pid)
  end

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})

    old = Application.get_env(:world_plane, :behaviour_worlds, [])
    Application.put_env(:world_plane, :behaviour_worlds, [MoodyWorld, BlindWorld])

    on_exit(fn ->
      Application.put_env(:world_plane, :behaviour_worlds, old)
      Application.delete_env(:workbench_web, :moody_world)
    end)

    n = System.unique_integer([:positive])
    %{id: "agent-320-#{n}", owner: "owner-320-#{n}-abcdefghijkl"}
  end

  defp conn(owner), do: build_conn() |> Plug.Test.init_test_session(%{"owner_id" => owner})

  defp start(id, maze, opts \\ []) do
    blanket = Keyword.get(opts, :blanket, Blanket.maze_default())

    walls =
      for {{c, r}, :wall} <- maze.grid, do: r * maze.width + c

    {c, r} = maze.start

    bundle =
      BundleBuilder.for_maze(
        width: maze.width,
        height: maze.height,
        start_idx: r * maze.width + c,
        goal_idx: SpecCompiler.goal_idx(maze),
        walls: walls,
        blanket: blanket,
        horizon: 1,
        policy_depth: 1
      )

    {:ok, _, _} =
      Runtime.start_tracked_agent(
        %{
          agent_id: id,
          bundle: bundle,
          blanket: blanket,
          goal_idx: SpecCompiler.goal_idx(maze),
          spec_id: "example-l1-hello-pomdp"
        },
        Keyword.take(opts, [:world_id])
      )

    on_exit(fn -> Runtime.stop_agent(id) end)
    if owner = opts[:owner], do: :ok = RunOwners.claim_agent(id, owner)
    :ok
  end

  describe "#320" do
    test "an error from the world ends the run with a reason, and Reset revives it", %{id: id} do
      start(id, Worlds.tiny_open_goal())

      for answer <- [{:error, :boom}, :nonsense, :raise] do
        {:ok, pid, _} = Episode.attach(agent_id: id, world_id: :moody_world, max_steps: 9)
        assert {:ok, _} = Episode.step(pid)

        Application.put_env(:workbench_web, :moody_world, answer)
        assert {:error, {:world_failed, reason}} = Episode.step(pid)
        if answer == {:error, :boom}, do: assert(reason == :boom)
        assert Process.alive?(pid)
        assert %{steps: 1} = Episode.inspect_state(pid)

        # It stays failed, without asking the agent for yet another action.
        {:ok, before} = Runtime.state(id)
        assert {:error, {:world_failed, ^reason}} = Episode.step(pid)
        {:ok, later} = Runtime.state(id)
        assert later.agent.state.t == before.agent.state.t

        # The agent is free for another run meanwhile.
        {:ok, other, _} = Episode.attach(agent_id: id, world_id: :moody_world, max_steps: 9)
        :ok = Episode.stop(other)

        Application.put_env(:workbench_web, :moody_world, :ok)
        assert {:ok, :learning_kept} = Episode.reset(pid)
        assert {:ok, _} = Episode.step(pid)
        :ok = Episode.stop(pid)
      end
    end

    test "an agent can be attached again the moment its run was stopped", %{id: id} do
      start(id, Worlds.tiny_open_goal())

      for _ <- 1..60 do
        assert {:ok, pid, _} =
                 Episode.attach(agent_id: id, world_id: :tiny_open_goal, max_steps: 9)

        :ok = Episode.stop(pid)
        assert Registry.lookup(WorkbenchWeb.Episode.Leases, id) == []
      end
    end

    test "a world without current_observation/1 is refused before anything starts", %{id: id} do
      start(id, Worlds.tiny_open_goal())

      assert {:error, {:world_not_observable, :blind_world}} =
               Episode.check_compatibility(id, :blind_world)

      assert {:error, {:world_not_observable, :blind_world}} =
               Episode.attach(agent_id: id, world_id: :blind_world, max_steps: 9)
    end
  end

  describe "#321 attach with a reduced blanket" do
    @walls [:wall_north, :wall_south, :wall_east, :wall_west]

    test "an agent that does not see every wall fits its own maze and no other", %{id: id} do
      maze = Worlds.corridor_turns()
      full = Blanket.maze_default()

      # The same size, with the wall layout mirrored.
      for {omitted, n} <- Enum.with_index([[:wall_west], [:wall_north, :wall_east], @walls]) do
        id = "#{id}-#{n}"
        blanket = Blanket.with_observation_channels(full, full.observation_channels -- omitted)
        start(id, maze, blanket: blanket)
        assert Episode.check_compatibility(id, maze.id) == :ok, inspect(omitted)

        assert {:ok, pid, _} = Episode.attach(agent_id: id, world_id: maze.id, max_steps: 4)
        assert {:ok, _} = Episode.step(pid)
        :ok = Episode.stop(pid)
      end
    end

    test "a maze of the same size with other walls is still refused", %{id: id} do
      [a, b] = for id <- [:forked_paths, :deceptive_dead_end], do: Worlds.fetch(id)
      assert {a.width, a.height} == {b.width, b.height}
      full = Blanket.maze_default()

      for {omitted, n} <- Enum.with_index([[], [:wall_west], @walls]) do
        id = "#{id}-#{n}"
        blanket = Blanket.with_observation_channels(full, full.observation_channels -- omitted)
        start(id, a, blanket: blanket)
        assert {:error, {:structure, _}} = Episode.check_compatibility(id, b.id), inspect(omitted)
      end
    end

    test "in the frog pond the cue moves the belief between look-alike tiles" do
      maze = Worlds.frog_pond()
      recipe = WorkbenchWeb.Cookbook.Loader.get("multimodal-two-channel-frog")
      {:ok, %{spec: spec}} = WorkbenchWeb.Cookbook.RecipeSpec.from_recipe(recipe)
      {:ok, bundle, _} = SpecCompiler.compile(spec, maze)

      belief = fn cue ->
        _channels =
          Map.new([:wall_north, :wall_south, :wall_east, :wall_west], &{&1, :open})
          |> Map.merge(%{goal_cue: cue, tile: :empty, wall_hit: :clear})

        obs = AgentPlane.ObsAdapter.obs_index(0, false, false, cue, false)
        row = Enum.at(bundle.a, obs)
        {Enum.at(row, 1 * maze.width + 1), Enum.at(row, 1 * maze.width + 3)}
      end

      {left, right} = belief.(:east)
      assert left > 2 * right
      {left, right} = belief.(:west)
      assert right > 2 * left
    end
  end

  describe "#332 attach" do
    test "the maze the agent was built for is chosen", %{id: id, owner: owner} do
      for world <- [:forked_paths, :hierarchical_maze] do
        id = "#{id}-#{world}"
        start(id, Worlds.fetch(world), world_id: world, owner: owner)
        {:ok, v, _} = live(conn(owner), "/studio/new?agent=#{id}")
        assert has_element?(v, "#studio-world option[value=#{world}][selected]")

        render_click(v, "start_attach", %{})
        {path, _} = assert_redirect(v)
        assert path =~ "/studio/run/"
      end

      # Picking another agent in the list moves the maze with it.
      {:ok, v, _} = live(conn(owner), "/studio/new")
      render_change(v, "select_agent", %{"agent_id" => "#{id}-hierarchical_maze"})
      assert has_element?(v, "#studio-world option[value=hierarchical_maze][selected]")
    end

    test "without a stored maze the first one that fits is chosen", %{id: id, owner: owner} do
      start(id, Worlds.forked_paths(), owner: owner)
      assert {:ok, %{world_id: nil}} = Instances.get(id)
      {:ok, v, _} = live(conn(owner), "/studio/new?agent=#{id}")
      assert has_element?(v, "#studio-world option[value=forked_paths][selected]")
    end
  end

  describe "#333" do
    test "a signal page renders data with any kind of key", %{id: id, owner: owner} do
      # Glass shows a signal only to the owner of its agent.
      :ok = RunOwners.claim_agent(id, owner)

      event =
        Event.new(%{
          type: "world.terminal",
          provenance: %{agent_id: id},
          data: %{<<255>> => 1, {1, 2} => %{<<254>> => "x"}}
        })

      :ok = EventLog.append(event)
      EventLog.Writer.flush()
      {:ok, _, html} = live(conn(owner), "/glass/signal/#{event.id}")
      assert html =~ "world.terminal"
    end

    test "Back after Save shows the spec in the address bar", %{owner: owner} do
      source = "example-l1-hello-pomdp"
      {:ok, v, _} = live(conn(owner), "/builder/#{source}")
      render_click(v, "save_spec", %{})
      fork = assert_patch(v)
      refute fork =~ source
      spec = fn -> :sys.get_state(v.pid).socket.assigns.spec.id end
      assert "/builder/" <> spec.() == fork

      render_patch(v, "/builder/#{source}")
      assert spec.() == source
      render_patch(v, fork)
      assert "/builder/" <> spec.() == fork
    end

    test "Studio and Labs refuse a spec the Builder refuses, and say why", %{owner: owner} do
      {:ok, spec} = AgentRegistry.fetch_spec("example-l1-hello-pomdp")
      topology = Map.update!(spec.topology, :nodes, &Enum.reject(&1, fn n -> n.type == "act" end))
      ids = MapSet.new(topology.nodes, & &1.id)
      edges = Enum.filter(topology.edges, &(&1.from_node in ids and &1.to_node in ids))

      {:ok, _} =
        AgentRegistry.register_spec(%{
          spec
          | id: "no-act-333",
            topology: %{topology | edges: edges}
        })

      {:ok, v, _} = live(conn(owner), "/studio/new")
      render_click(v, "set_flow", %{"flow" => "spec"})
      html = render_change(v, "select_spec", %{"spec_id" => "no-act-333"})
      assert html =~ "A act block is required" or html =~ "act block is required"
      render_click(v, "start_from_spec", %{})
      assert Instances.list(spec_id: "no-act-333") == []

      {:ok, _, html} = live(conn(owner), "/labs?spec_id=no-act-333")
      assert html =~ "act block is required"
    end

    test "an attached run may take as many steps as any other run in that maze",
         %{id: id, owner: owner} do
      start(id, Worlds.hierarchical_maze(), world_id: :hierarchical_maze, owner: owner)
      {:ok, v, _} = live(conn(owner), "/studio/new?agent=#{id}")
      render_click(v, "start_attach", %{})
      {path, _} = assert_redirect(v)
      sid = path |> String.split("/") |> List.last()
      assert Episode.inspect_state(sid).max_steps == 11 * 11 * 4
    end
  end
end
