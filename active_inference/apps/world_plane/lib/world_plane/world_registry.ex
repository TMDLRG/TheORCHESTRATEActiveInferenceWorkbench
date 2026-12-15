defmodule WorldPlane.WorldRegistry do
  @moduledoc """
  Uniform lookup + boot for any registered world.  S1 of the Studio plan.

  For each registered world (either a built-in maze or a future custom
  world implementing `WorldPlane.WorldBehaviour`), this module exposes a
  single API so `WorkbenchWeb.Episode` (and the Studio LiveViews)
  don't need to special-case maze-vs-custom code paths.

  Current registrations:

    * All mazes in `WorldPlane.Worlds.all/0` -- wired via `WorldPlane.Engine`.
    * Modules implementing `WorldPlane.WorldBehaviour`, opted in with
      `config :world_plane, :behaviour_worlds, [MyWorld]`. They are listed by
      `all/0`, and `name/1`, `blanket/1`, `dims/1`, `boot/2`, `step/2`,
      `terminal?/1`, `reset/1` and `stop/1` dispatch to the module. The two
      built-in behaviour worlds (`BirdMeadow`, `BirdsongCallResponse`) are
      resolvable by id but are NOT listed (their episodes are
      `MeadowEpisode`/`BirdsongEpisode`, not the generic maze `Episode`).
    * Booting a behaviour world runs `boot/1` in a small holder process that
      outlives the caller, so killing the LiveView that booted the world does
      not kill it (the maze `Engine` has always been started unlinked).

  `WorldPlane.ContinuousWorlds` is intentionally NOT registered here --
  continuous recipes use the G4 `ContinuousStep` action directly and do
  not participate in the Episode runner (there is no supervised
  continuous-time engine yet).
  """

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.{Engine, Maze, Worlds}

  @type world_id :: atom()

  @doc "Return every world id known to the registry."
  @spec all() :: [world_id()]
  def all do
    Enum.map(Worlds.all(), & &1.id) ++ Enum.map(configured_modules(), & &1.id())
  end

  @builtin_behaviour_worlds [
    WorldPlane.Worlds.BirdMeadow,
    WorldPlane.Worlds.BirdsongCallResponse
  ]

  defp configured_modules, do: Application.get_env(:world_plane, :behaviour_worlds, [])

  @doc "The `WorldBehaviour` module registered under `world_id`, or `nil`."
  @spec behaviour_module(world_id()) :: module() | nil
  def behaviour_module(world_id) do
    Enum.find(configured_modules() ++ @builtin_behaviour_worlds, fn mod ->
      Code.ensure_loaded?(mod) and function_exported?(mod, :id, 0) and mod.id() == world_id
    end)
  end

  # Module that booted the running world `pid` (nil for maze engines).
  defp module_of(pid) when is_pid(pid) do
    case Registry.lookup(WorldPlane.Registry, {:world_module, pid}) do
      [{_holder, mod}] -> mod
      _ -> nil
    end
  end

  defp module_of(_), do: nil

  @doc "Human-readable name for a world."
  @spec name(world_id()) :: String.t() | nil
  def name(world_id) do
    case Worlds.fetch(world_id) do
      %Maze{name: n} -> n
      _ -> with mod when not is_nil(mod) <- behaviour_module(world_id), do: mod.name()
    end
  end

  @doc "Blanket the world publishes.  Matches the agent's blanket on compat check."
  @spec blanket(world_id()) :: Blanket.t() | nil
  def blanket(world_id) do
    case Worlds.fetch(world_id) do
      %Maze{} -> Blanket.maze_default()
      _ -> with mod when not is_nil(mod) <- behaviour_module(world_id), do: mod.blanket()
    end
  end

  @doc """
  Dimensional summary used by `Episode.check_compatibility/2`.
  Mazes share a common observation layout via `AgentPlane.ObsAdapter`
  (640-way combined modality); `n_states` is width × height (twice that for a cue maze).
  """
  @spec dims(world_id()) :: %{n_obs: pos_integer(), n_states: pos_integer() | :any} | nil
  def dims(world_id) do
    case Worlds.fetch(world_id) do
      %Maze{} = maze ->
        # A cue maze's model has the tiles once per context (which arm pays).
        contexts = if maze.cue_tile, do: 2, else: 1
        %{n_obs: 640, n_states: maze.width * maze.height * contexts}

      _ ->
        with mod when not is_nil(mod) <- behaviour_module(world_id), do: mod.dims()
    end
  end

  @doc "Boot a running instance of the world.  Returns {:ok, pid}."
  @spec boot(world_id(), keyword()) :: {:ok, pid()} | {:error, term()}
  def boot(world_id, opts \\ []) do
    case Worlds.fetch(world_id) do
      %Maze{} = maze ->
        blanket = Keyword.get(opts, :blanket, Blanket.maze_default())
        run_id = Keyword.get(opts, :run_id, "world-#{rand_id()}")

        with :ok <- WorldPlane.BlanketCheck.validate(run_id, blanket) do
          # Studio fix: unlinked start so the world engine survives LV
          # push_navigate.  Uses the same registry Engine.start_link uses,
          # so subsequent `Engine.apply_action/2` lookups by run_id succeed.
          GenServer.start(
            WorldPlane.Engine,
            %{maze: maze, blanket: blanket, run_id: run_id},
            name: {:via, Registry, {WorldPlane.Registry, run_id}}
          )
        end

      nil ->
        case behaviour_module(world_id) do
          nil -> {:error, {:unknown_world, world_id}}
          mod -> boot_behaviour(mod, opts)
        end
    end
  end

  # Run `mod.boot/1` in a holder that outlives the caller and records the module
  # for later dispatch. The holder exits when the world does.
  defp boot_behaviour(mod, opts) do
    parent = self()
    ref = make_ref()

    {holder, mon} =
      spawn_monitor(fn ->
        case mod.boot(opts) do
          {:ok, pid} ->
            {:ok, _} = Registry.register(WorldPlane.Registry, {:world_module, pid}, mod)
            send(parent, {ref, {:ok, pid}})
            wm = Process.monitor(pid)

            receive do
              {:DOWN, ^wm, :process, _, _} -> :ok
            end

          other ->
            send(parent, {ref, other})
        end
      end)

    receive do
      {^ref, {:ok, pid}} ->
        Process.demonitor(mon, [:flush])
        {:ok, pid}

      {^ref, {:error, _} = err} ->
        Process.demonitor(mon, [:flush])
        err

      {^ref, other} ->
        Process.demonitor(mon, [:flush])
        {:error, {:boot_failed, other}}

      {:DOWN, ^mon, :process, ^holder, reason} ->
        {:error, {:boot_failed, reason}}
    after
      30_000 -> {:error, :boot_timeout}
    end
  end

  @doc "Apply an action to a running world instance."
  @spec step(pid(), ActionPacket.t()) ::
          {:ok, SharedContracts.ObservationPacket.t()} | {:error, term()}
  def step(pid, %ActionPacket{} = action) do
    cond do
      not live?(pid) -> {:error, :not_running}
      mod = module_of(pid) -> mod.step(pid, action)
      true -> Engine.apply_action(pid, action)
    end
  catch
    :exit, _ -> {:error, :not_running}
  end

  @doc """
  The world's current observation without advancing time. Maze engines answer
  directly; a behaviour world must export `current_observation/1`.
  """
  @spec current_observation(pid()) :: SharedContracts.ObservationPacket.t()
  def current_observation(pid) do
    case module_of(pid) do
      nil -> Engine.current_observation(pid)
      mod -> mod.current_observation(pid)
    end
  end

  @doc """
  Whether `WorkbenchWeb.Episode` can drive this world: mazes can, a behaviour world
  only when it exports the optional `current_observation/1` (issue #320).
  """
  @spec observable?(world_id()) :: boolean()
  def observable?(world_id) do
    case Worlds.fetch(world_id) do
      %Maze{} ->
        true

      _ ->
        mod = behaviour_module(world_id)
        not is_nil(mod) and function_exported?(mod, :current_observation, 1)
    end
  end

  @doc """
  A uniform read of a running world for run summaries: `%{terminal?, maze, pos,
  history, run_id}`. Behaviour worlds report `maze: nil, pos: nil, history: []`.
  """
  @spec peek(pid()) :: map()
  def peek(pid) do
    case module_of(pid) do
      nil ->
        Engine.peek(pid)

      mod ->
        %{
          terminal?: mod.terminal?(pid),
          maze: nil,
          pos: nil,
          history: [],
          run_id: "#{mod.id()}-#{:erlang.phash2(pid)}"
        }
    end
  end

  @doc "Is this running world instance in a terminal state?"
  @spec terminal?(pid()) :: boolean()
  def terminal?(pid) do
    cond do
      not live?(pid) ->
        false

      mod = module_of(pid) ->
        mod.terminal?(pid)

      true ->
        case Engine.peek(pid) do
          %{terminal?: t} -> t
          _ -> false
        end
    end
  catch
    :exit, _ -> false
  end

  @doc "Reset a running world instance to its initial state."
  @spec reset(pid()) :: :ok | {:error, :not_running}
  def reset(pid) do
    cond do
      not live?(pid) ->
        {:error, :not_running}

      mod = module_of(pid) ->
        with {:error, _} = refused <- mod.reset(pid), do: refused, else: (_ -> :ok)

      true ->
        _ = Engine.reset(pid)
        :ok
    end
  catch
    :exit, _ -> {:error, :not_running}
  end

  @doc "Stop a running world instance."
  @spec stop(pid()) :: :ok
  def stop(pid) do
    case module_of(pid) do
      nil ->
        Engine.stop(pid)

      mod ->
        try do
          mod.stop(pid)
        catch
          :exit, _ -> :ok
        end

        :ok
    end
  end

  defp live?(pid) when is_pid(pid), do: Process.alive?(pid)
  defp live?(_), do: false

  defp rand_id, do: :crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false)
end
