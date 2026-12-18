defmodule WorkbenchWeb.Episode do
  @moduledoc """
  Orchestrates a maze episode by running two plane-independent APIs side by side.

  This module deliberately sits in the `workbench_web` app so that neither
  plane needs to import the other. The only symbols it uses from each plane
  are public:

    * `WorldPlane` — `start_run/1`, `Engine.current_observation/1`,
       `Engine.apply_action/2`, `Engine.stop/1`.
    * `AgentPlane` — JIDO-native `ActiveInferenceAgent.cmd/2` and friends.

  It passes information only via `SharedContracts` packets. In particular, it
  never reads the world's maze grid, nor the agent's belief tensors, to pass
  one into the other. The loop is:

      packet_from_world ──▶ agent.cmd(Step, %{observation: packet}) ──▶ action_packet
      action_packet ──▶ Engine.apply_action ──▶ next packet_from_world

  This makes the Markov-blanket crossing explicit and inspectable.
  """

  use GenServer

  require Logger

  alias AgentPlane.ActiveInferenceAgent

  alias AgentPlane.Actions.{
    Act,
    BeginEpisode,
    HierarchicalPlan,
    Perceive,
    Plan,
    SophisticatedPlan
  }

  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.{HaltOnError, Runtime}
  alias SharedContracts.ActionPacket
  alias WorldModels.{Bus, Event, EventLog}
  alias WorldPlane.Engine

  @type t :: %{
          world_pid: pid(),
          world_run_id: String.t(),
          agent: struct(),
          steps: non_neg_integer(),
          max_steps: non_neg_integer(),
          history: [%{obs: any(), action: atom() | nil, terminal?: boolean()}]
        }

  # -- Public API -------------------------------------------------------------

  @doc """
  Start an episode.

  Required opts:
    * `:maze` — a `WorldPlane.Maze.t()`
    * `:blanket` — a `SharedContracts.Blanket.t()`
    * `:bundle` — a POMDP bundle from `AgentPlane.BundleBuilder`
    * `:agent_id` — string
    * `:max_steps` — positive integer
    * `:goal_idx` — index the agent believes to be the goal

  Optional:
    * `:session_id` — string to register under `WorkbenchWeb.Episode.Registry`.
    * `:planner_mode` — `:naive` (default) | `:sophisticated` | `:none` |
      `:hierarchical`, with `:planner_params`. The planner follows the bundle: a
      two-level bundle (`AgentPlane.BundleBuilder.TwoLevel`) is always planned with
      `AgentPlane.Actions.HierarchicalPlan`, whatever is asked for, and a one-level
      bundle never is. For a two-level agent `:planner_params` may hold `:message`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    session_id = Keyword.get(opts, :session_id, random_id())
    name = {:via, Registry, {WorkbenchWeb.Episode.Registry, session_id}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Like `start_link/1` but unlinked from the caller.

  LiveView pages that want their episode to survive `push_navigate`
  (the user clicking Guide / Credits / any other nav link) call this
  instead of `start_link/1`.  The episode remains registered under
  `WorkbenchWeb.Episode.Registry` so the user can return to it via the
  "Running sessions" chip or by URL.

  Used by `LabsLive.Run` and `StudioLive.Run`.  Studio's `attach/1`
  also uses unlinked `GenServer.start` for the same reason.
  """
  @spec start_detached(keyword()) :: GenServer.on_start()
  def start_detached(opts) do
    session_id = Keyword.get(opts, :session_id, random_id())
    name = {:via, Registry, {WorkbenchWeb.Episode.Registry, session_id}}
    GenServer.start(__MODULE__, Keyword.put(opts, :detached?, true), name: name)
  end

  @doc """
  Studio S3 -- attach an episode to an already-running agent.

  Unlike `start_link/1`, this does NOT spawn a new `Jido.AgentServer`.
  It looks up the existing agent via `AgentPlane.Runtime.state/1`, reads
  its bundle + blanket + goal_idx, runs a compatibility preflight against
  the target world, then boots a `WorkbenchWeb.Episode` in `:attached`
  mode that drives the existing agent through the world.

  The new world is at its start, so the agent begins a new episode: its belief about where
  it is returns to D, what it has learned stays. Otherwise its process is untouched except
  that Episode.step sends it signals via Runtime.  Detaching (`stop_attached/1`)
  leaves the agent `:live` and only stops the Episode + the world.

  Required opts:
    * `:agent_id` -- must be a live agent tracked in `AgentPlane.Instances`.
    * `:world_id` -- atom id known to `WorldPlane.WorldRegistry`.
    * `:max_steps` -- positive integer.

  Optional:
    * `:session_id` -- string.
    * `:planner_mode` -- `:naive | :sophisticated | :none` (default `:naive`).
  """
  @spec attach(keyword()) :: {:ok, pid(), String.t()} | {:error, term()}
  def attach(opts) do
    agent_id = Keyword.fetch!(opts, :agent_id)
    world_id = Keyword.fetch!(opts, :world_id)

    with :ok <- check_lease(agent_id),
         :ok <- check_compatibility(agent_id, world_id),
         {:ok, srv} <- AgentPlane.Runtime.state(agent_id),
         agent_state = srv.agent.state,
         {:ok, world_pid} <- WorldPlane.WorldRegistry.boot(world_id, blanket: agent_state.blanket) do
      session_id = Keyword.get(opts, :session_id, random_id())

      attach_opts =
        [
          session_id: session_id,
          mode: :attached,
          agent_id: agent_id,
          agent_pid: AgentPlane.Runtime.whereis(agent_id),
          bundle: agent_state.bundle,
          blanket: agent_state.blanket,
          goal_idx: agent_state.goal_idx,
          attached_world_pid: world_pid,
          max_steps: Keyword.fetch!(opts, :max_steps),
          planner_mode: Keyword.get(opts, :planner_mode, :naive),
          planner_params: Keyword.get(opts, :planner_params, %{}),
          extra_actions: Keyword.get(opts, :extra_actions, []),
          perceive_params: Keyword.get(opts, :perceive_params, %{}),
          learner_params: Keyword.get(opts, :learner_params, %{})
        ]

      name = {:via, Registry, {WorkbenchWeb.Episode.Registry, session_id}}

      # Studio fix: use unlinked `GenServer.start` so the Episode survives
      # when the caller LV (Studio.New, or the cookbook controller) finishes
      # push_navigating to /studio/run/:session_id.  The Run LV then looks
      # the Episode up by session_id via the shared Registry.
      case GenServer.start(__MODULE__, attach_opts, name: name) do
        {:ok, pid} ->
          {:ok, pid, session_id}

        {:error, reason} ->
          # Issue #23: the world was booted before the Episode; don't leak it
          # when the Episode cannot start (duplicate session, lease taken...).
          _ = catch_exit_stop(world_pid)
          {:error, reason}
      end
    end
  end

  defp catch_exit_stop(pid) do
    if Process.alive?(pid), do: WorldPlane.WorldRegistry.stop(pid)
  catch
    _, _ -> :ok
  end

  # Issue #41: refuse early (before booting a world) when another Episode
  # already drives this agent. `init/1` re-checks atomically via the registry.
  defp check_lease(agent_id) do
    case Registry.lookup(WorkbenchWeb.Episode.Leases, agent_id) do
      [{pid, _}] -> if Process.alive?(pid), do: {:error, :already_attached}, else: :ok
      [] -> :ok
    end
  end

  @doc """
  Planner options (`:planner_mode`, `:planner_params`) for attaching the
  agent built from `spec_id` to `maze` (issue #153): what `SpecCompiler`
  decided for that spec's topology, so Studio runs the planner the UI tag
  advertises. `[]` when the spec cannot be compiled (attach then uses the
  naive planner, as before).
  """
  @spec planner_opts(String.t() | nil, term()) :: keyword()
  def planner_opts(spec_id, maze) when is_binary(spec_id) and not is_nil(maze) do
    with {:ok, spec} <- WorldModels.AgentRegistry.fetch_spec(spec_id),
         {:ok, _bundle, agent_opts} <-
           WorkbenchWeb.SpecCompiler.compile(spec, maze,
             blanket: SharedContracts.Blanket.maze_default()
           ) do
      WorkbenchWeb.SpecCompiler.episode_opts(agent_opts)
    else
      _ -> []
    end
  end

  def planner_opts(_spec_id, _maze), do: []

  @doc "Step budget of a run in `maze`: four visits per tile, as Labs and Studio use."
  @spec max_steps(WorldPlane.Maze.t()) :: pos_integer()
  def max_steps(maze), do: maze.width * maze.height * 4

  @doc """
  Studio S3 -- compatibility preflight.  Refuses to attach a mismatched
  {agent, world} pair.  Returns `:ok` or a structured error suitable
  for UI display.

  Checks:

    * The agent is running and answers.
    * World id is registered in `WorldPlane.WorldRegistry`.
    * The world can be observed without a step (`WorldRegistry.observable?/1`).
    * Bundle dims match world dims (n_obs, n_states).
    * The agent's model has the maze's walls, as far as its blanket sees them.
    * A two-level agent (`AgentPlane.BundleBuilder.TwoLevel`) fits a maze of its own
      size whose regions (`WorldPlane.Regions`) are the ones its model was built with;
      its observations are wider than a maze's usual 640, so it is checked by its
      region map instead.
  """
  @spec check_compatibility(String.t(), atom()) ::
          :ok
          | {:error, {:unknown_agent, String.t()}}
          | {:error, {:agent_not_running, String.t()}}
          | {:error, {:agent_busy, String.t()}}
          | {:error, {:unknown_world, atom()}}
          | {:error, {:world_not_observable, atom()}}
          | {:error, {:dims, map()}}
          | {:error, {:structure, map()}}
  def check_compatibility(agent_id, world_id) do
    with {:ok, srv} <- AgentPlane.Runtime.state(agent_id),
         world_dims when is_map(world_dims) <- WorldPlane.WorldRegistry.dims(world_id),
         {:observable, true} <- {:observable, WorldPlane.WorldRegistry.observable?(world_id)} do
      agent_dims = srv.agent.state.bundle[:dims] || %{}

      cond do
        TwoLevel.two_level?(srv.agent.state.bundle) ->
          check_two_level(srv.agent.state.bundle, world_id, world_dims)

        agent_dims[:n_obs] == world_dims.n_obs and
            world_dims.n_states in [:any, agent_dims[:n_states]] ->
          check_structure(srv.agent.state.bundle, srv.agent.state.blanket, world_id)

        true ->
          {:error, {:dims, %{agent: agent_dims, world: world_dims}}}
      end
    else
      # Issue #218: a stopped or busy agent is an answer, not a crash.
      {:error, :timeout} ->
        {:error, {:agent_busy, agent_id}}

      {:error, :not_found} ->
        case AgentPlane.Instances.get(agent_id) do
          {:ok, _} -> {:error, {:agent_not_running, agent_id}}
          :error -> {:error, {:unknown_agent, agent_id}}
        end

      nil ->
        {:error, {:unknown_world, world_id}}

      {:observable, false} ->
        {:error, {:world_not_observable, world_id}}

      other ->
        {:error, other}
    end
  end

  # A two-level agent's model holds the region of every open tile. It fits a maze of the
  # same size whose own partition is that map: the same open tiles (so the same walls)
  # cut into the same regions. Anything that is not a maze, a cue maze, and a maze of
  # another size do not fit.
  defp check_two_level(bundle, world_id, world_dims) do
    agent_dims = bundle[:dims] || %{}

    case WorldPlane.Worlds.fetch(world_id) do
      %WorldPlane.Maze{cue_tile: nil, width: width, height: height} = maze
      when width == agent_dims.width and height == agent_dims.height ->
        regions =
          Map.new(WorldPlane.Regions.partition(maze), fn {{c, r}, region} ->
            {r * width + c, region}
          end)

        if regions == bundle.two_level.region_of,
          do: :ok,
          else: {:error, {:structure, %{world: world_id, reason: :wall_layout_differs}}}

      _ ->
        {:error, {:dims, %{agent: agent_dims, world: world_dims}}}
    end
  end

  # Issue #45: equal dimensions are not enough -- two mazes of the same size
  # have different wall layouts, so a bundle whose likelihood A was built for one
  # would silently mis-infer in the other. Compare, per state, which wall
  # signature (obs_idx div 40) the A column emits, against the world's own.
  # A spec with its own A (uniform, custom...) encodes no maze, so there is
  # nothing to compare (issue #187). If the comparison itself raises, the attach
  # is refused with `reason: :check_failed` and the exception's message.
  #
  # The reference is built for the agent's OWN blanket: a blanket may leave out wall
  # channels, and then A says nothing about those walls (issue #321). B knows every
  # wall, so it is compared where A cannot tell.
  defp check_structure(%{geometry: :custom}, _blanket, _world_id), do: :ok

  defp check_structure(bundle, blanket, world_id) do
    with %WorldPlane.Maze{} = maze <- WorldPlane.Worlds.fetch(world_id),
         agent_a when is_list(agent_a) <- bundle[:a] do
      walls =
        maze.grid
        |> Enum.filter(fn {_, t} -> t == :wall end)
        |> Enum.map(fn {{c, r}, _} -> r * maze.width + c end)

      expected =
        AgentPlane.BundleBuilder.for_maze(
          [
            width: maze.width,
            height: maze.height,
            start_idx: 0,
            goal_idx: 0,
            walls: walls,
            blanket: blanket,
            horizon: 1,
            policy_depth: 1
          ] ++ WorkbenchWeb.SpecCompiler.cue_task_opts(maze)
        )

      same_a? = wall_signatures(agent_a) == wall_signatures(expected.a)

      all_walls? =
        [:wall_north, :wall_east, :wall_south, :wall_west] -- blanket.observation_channels == []

      if same_a? and (all_walls? or moves(bundle.b) == moves(expected.b)) do
        :ok
      else
        {:error, {:structure, %{world: world_id, reason: :wall_layout_differs}}}
      end
    else
      _ -> :ok
    end
  rescue
    # #45 note: a check that could not run proves nothing, so it refuses the attach
    # (it used to answer :ok and let a possibly mismatched agent through).
    e ->
      {:error,
       {:structure, %{world: world_id, reason: :check_failed, error: Exception.message(e)}}}
  end

  # Per action, where each tile most likely leads.
  defp moves(b) do
    Map.new(b, fn {action, matrix} ->
      {action,
       matrix
       |> Enum.zip_with(& &1)
       |> Enum.map(fn column ->
         column |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1)
       end)}
    end)
  end

  defp wall_signatures(a) do
    a
    |> Enum.zip_with(& &1)
    |> Enum.map(fn column ->
      {_max, idx} = column |> Enum.with_index() |> Enum.max_by(&elem(&1, 0))
      # obs_idx = (wall_sig * 4 + goal * 2 + hit) * 10 + cue * 2 + start
      idx |> div(10) |> div(4)
    end)
  end

  @doc """
  Studio S3 -- stop an attached episode without killing the agent.

  Stops the Episode + the world but leaves the agent `:live` in its
  current state.  The caller can re-attach later or transition the agent
  to `:stopped` / `:archived` / `:trashed` via `AgentPlane.Runtime`.
  """
  @spec stop_attached(pid() | String.t()) :: :ok
  def stop_attached(ref), do: stop(ref)

  # Per-step compute grows with policy_depth — at depth 5 the pure
  # path does sweep_state_beliefs over 4⁵=1024 policies, which can
  # push a single Episode.step past the default 5s GenServer call
  # timeout on a cold start. Cutting an action off takes time too (its state is
  # copied, seconds for a large model), hence the room above the step budget.
  @step_timeout_ms 45_000

  # What one step may spend on its actions: less than the caller waits, so the
  # caller gets the structured error instead of a call timeout.
  # Overridable as `config :workbench_web, :episode_step_budget_ms`.
  defp step_budget_ms, do: Application.get_env(:workbench_web, :episode_step_budget_ms, 28_000)

  @typedoc "Why a call could not be answered: the Episode is gone, or too busy."
  @type call_error :: {:error, :noproc | :timeout}

  # Issue #184: these are public functions with documented return values; a dead
  # or busy Episode is an `{:error, reason}`, not an exit in the caller.
  defp call(ref, msg) do
    case whereis(ref) do
      nil -> {:error, :noproc}
      pid -> GenServer.call(pid, msg, @step_timeout_ms)
    end
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, _ -> {:error, :noproc}
  end

  @spec step(pid() | String.t()) :: {:ok, map()} | {:done, map()} | {:error, term()}
  def step(ref), do: call(ref, :step)

  @spec inspect_state(pid() | String.t()) :: map() | call_error()
  def inspect_state(ref), do: call(ref, :inspect_state)

  @doc """
  Start over. A run in this process (Labs, `/world`) builds its agent anew around the model
  it has, including what was learned. An attached or supervised agent lives in its own
  process: it begins a new episode (`AgentPlane.Actions.BeginEpisode`) but
  keeps what it has learned, which the answer says: `{:ok, :learning_kept}`.
  """
  @spec reset(pid() | String.t()) ::
          :ok
          | {:ok, :learning_kept}
          | {:error, :already_attached | {:agent_unavailable | :world_failed, term()}}
          | call_error()
  def reset(ref), do: call(ref, :reset)

  @doc """
  Start the next episode: the world returns to its starting state and the agent's belief
  about where it is returns to its prior D, while its **model and Dirichlet counts are
  kept**. Used by the multi-episode run loop: the agent re-enters the same maze and
  should benefit from everything it has already learned.

  (The belief used to be kept too. The agent then started each episode sure that it still
  stood on the goal, walked from the wrong tile and learned the wrong tiles' observations.)
  """
  @spec reset_world(pid() | String.t()) ::
          :ok
          | {:error, :already_attached | {:agent_unavailable | :world_failed, term()}}
          | call_error()
  def reset_world(ref), do: call(ref, :reset_world)

  # How long an Episode may finish the step it is in before it is killed.
  defp stop_grace_ms, do: Application.get_env(:workbench_web, :episode_stop_grace_ms, 5_000)

  @doc """
  Stop an episode: its world, its registrations and -- in `:supervised` mode --
  the AgentServer it started. An attached agent stays `:live`. Always `:ok`,
  also when the episode is already gone.

  An episode still busy after 5 seconds is killed, and what it owned is
  cleaned up from its registry entry (issue #184: the old cleanup asked the busy
  process for its state, gave up after 5 s and leaked the world). `grace_ms` is for a
  caller that knows better how long to wait.
  """
  @spec stop(pid() | String.t(), non_neg_integer() | nil) :: :ok
  def stop(ref, grace_ms \\ nil) do
    with pid when is_pid(pid) <- whereis(ref) do
      owned = owned_by(pid)

      try do
        GenServer.stop(pid, :normal, grace_ms || stop_grace_ms())
      catch
        :exit, {:timeout, _} -> kill(pid)
        :exit, _ -> :ok
      end

      # A no-op after a clean stop: `terminate/2` did it.
      release(owned)
    end

    :ok
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    end
  end

  # The Episode publishes what it owns as its registry value, so it can be read
  # without asking the (possibly busy) process.
  defp owned_by(pid) do
    case Registry.keys(WorkbenchWeb.Episode.Registry, pid) do
      [key | _] ->
        case Registry.lookup(WorkbenchWeb.Episode.Registry, key) do
          [{^pid, %{} = owned}] -> owned
          _ -> %{}
        end

      [] ->
        %{}
    end
  end

  defp release(owned) do
    cond do
      id = owned[:agent_id] -> Runtime.stop_agent(id)
      pid = owned[:agent_pid] -> if(Process.alive?(pid), do: Runtime.stop_agent(pid))
      true -> :ok
    end

    if pid = owned[:world_pid], do: catch_exit_stop(pid)
    :ok
  end

  # -- GenServer --------------------------------------------------------------

  @impl true
  def init(opts) do
    case do_init(opts) do
      {:ok, state} -> {:ok, state}
      {:error, reason} -> {:stop, reason}
    end
  end

  defp do_init(opts) do
    # So `terminate/2` (world + agent cleanup) also runs when the process that
    # started us goes away.
    Process.flag(:trap_exit, true)
    mode = Keyword.get(opts, :mode, :pure)
    blanket = Keyword.fetch!(opts, :blanket)
    bundle = Keyword.fetch!(opts, :bundle)
    agent_id = Keyword.fetch!(opts, :agent_id)
    goal_idx = Keyword.fetch!(opts, :goal_idx)

    # S3 -- in :attached mode, the caller has already booted the world and
    # the agent is already alive.  Otherwise start a fresh world from the
    # supplied :maze.
    {world_pid, world_run_id} =
      case mode do
        :attached ->
          pid = Keyword.fetch!(opts, :attached_world_pid)
          # The world was booted for this Episode alone; a crash of the Episode
          # must take it down.
          Process.link(pid)
          {pid, WorldPlane.WorldRegistry.peek(pid).run_id}

        _ ->
          maze = Keyword.fetch!(opts, :maze)
          {:ok, pid} = Engine.start_link(maze: maze, blanket: blanket)
          {pid, Engine.peek(pid).run_id}
      end

    {agent, agent_pid} =
      case mode do
        :pure ->
          a = ActiveInferenceAgent.fresh(agent_id, bundle, blanket, goal_idx: goal_idx)
          {a, nil}

        :supervised ->
          # Plan §12 Phase 3 — hand the agent to a real Jido.AgentServer
          # under AgentPlane.JidoInstance. The struct returned is the seed;
          # all subsequent state lives inside the server.
          spec = %{
            agent_id: agent_id,
            spec_id: Map.get(bundle, :spec_id),
            bundle: bundle,
            blanket: blanket,
            goal_idx: goal_idx
          }

          {:ok, ^agent_id, pid} = Runtime.start_agent(spec)
          {:ok, %Jido.AgentServer.State{} = srv} = Runtime.state(agent_id)
          {srv.agent, pid}

        :attached ->
          # Studio S3 -- the agent is already running; don't start a new one.
          {:ok, %Jido.AgentServer.State{} = srv} = Runtime.state(agent_id)
          {srv.agent, Keyword.get(opts, :agent_pid)}
      end

    # Issue #41: one Episode per attached agent. The lease dies with the
    # Episode (Registry unlinks on process exit); a second attach is refused
    # instead of fusing two worlds' observations into one agent.
    case take_lease(mode, agent_id) do
      {:error, :already_attached} ->
        # Our own world (booted by attach/1) must not outlive the refusal.
        if is_pid(world_pid), do: WorldPlane.WorldRegistry.stop(world_pid)
        {:error, :already_attached}

      :ok ->
        monitor_all(world_pid, agent_pid)
        publish_owned(world_pid, if(mode == :supervised, do: agent_pid), agent_id)
        state = init_state(opts, mode, world_pid, world_run_id, agent, agent_id, agent_pid)

        # An attached agent may come from an earlier run; this world is at its start. Asked
        # only now that the lease is ours, so no other run is driving the agent.
        if mode == :attached do
          with {:error, _} = err <- begin_episode(state) do
            WorldPlane.WorldRegistry.stop(world_pid)
            err
          end
        else
          {:ok, state}
        end
    end
  end

  defp publish_owned(world_pid, agent_pid, agent_id) do
    for key <- Registry.keys(WorkbenchWeb.Episode.Registry, self()) do
      Registry.update_value(WorkbenchWeb.Episode.Registry, key, fn _ ->
        %{
          world_pid: world_pid,
          agent_pid: agent_pid,
          # Only a supervised Episode owns its agent; by ID so a server the supervisor
          # restarted under a new pid is stopped too (issue #274).
          agent_id: if(agent_pid, do: agent_id)
        }
      end)
    end

    :ok
  end

  # Both modes watch their AgentServer (issue #220): an Episode left driving an
  # agent that was stopped and restarted would fuse two runs.
  defp monitor_all(world_pid, agent_pid) do
    for pid <- [world_pid, agent_pid], is_pid(pid), do: Process.monitor(pid)
    :ok
  end

  defp take_lease(:attached, agent_id) do
    me = self()

    case Registry.register(WorkbenchWeb.Episode.Leases, agent_id, nil) do
      {:ok, _} -> :ok
      {:error, {:already_registered, ^me}} -> :ok
      {:error, {:already_registered, _}} -> {:error, :already_attached}
    end
  end

  defp take_lease(_mode, _agent_id), do: :ok

  # Issue #219: a finished run no longer drives its agent, so it gives the agent
  # back at once. The result page keeps working; the Episode and its world go
  # away when nobody has touched them for a while.
  defp finished(%{mode: mode} = state) do
    if mode == :attached,
      do: Registry.unregister(WorkbenchWeb.Episode.Leases, state.agent_id)

    if state.expire_timer, do: Process.cancel_timer(state.expire_timer)
    timer = if state.detached?, do: Process.send_after(self(), :expire, finished_ttl_ms())
    %{state | expire_timer: timer}
  end

  defp resumed(state) do
    if state.expire_timer, do: Process.cancel_timer(state.expire_timer)
    %{state | expire_timer: nil, world_failed: nil}
  end

  defp finished_ttl_ms,
    do: Application.get_env(:workbench_web, :episode_finished_ttl_ms, :timer.minutes(30))

  defp init_state(opts, mode, world_pid, world_run_id, agent, agent_id, agent_pid) do
    planner_mode = planner_for(agent.state.bundle, Keyword.get(opts, :planner_mode, :naive))
    planner_params = Keyword.get(opts, :planner_params, %{})
    extra_actions = Keyword.get(opts, :extra_actions, [])
    max_steps = Keyword.fetch!(opts, :max_steps)

    state = %{
      world_pid: world_pid,
      world_run_id: world_run_id,
      agent: agent,
      agent_id: agent_id,
      agent_pid: agent_pid,
      mode: mode,
      world_failed: nil,
      planner_mode: planner_mode,
      planner_params: planner_params,
      extra_actions: extra_actions,
      # Issue #187: `perceive.n_iters` and the learners' concentration / rate
      # from the canvas.
      perceive_params: Keyword.get(opts, :perceive_params, %{}),
      learner_params: Keyword.get(opts, :learner_params, %{}),
      steps: 0,
      max_steps: max_steps,
      history: [],
      # Nobody owns a detached Episode's lifetime; see `finished/1`.
      detached?: mode == :attached or Keyword.get(opts, :detached?, false),
      expire_timer: nil
    }

    state
  end

  # The planner follows the bundle, not the request: a two-level model is always planned
  # by HierarchicalPlan (a naive Plan would leave its upper level out without a word),
  # and a one-level model never is.
  defp planner_for(bundle, requested) do
    case {TwoLevel.two_level?(bundle), requested} do
      {true, _} -> :hierarchical
      {false, :hierarchical} -> :naive
      {false, other} -> other
    end
  end

  # Issue #320: the world refused the last action. An agent in its AgentServer has
  # already perceived and chosen, so going on would count that step twice; only a reset
  # puts agent and world together again.
  @impl true
  def handle_call(:step, _from, %{world_failed: {:agent_unavailable, _} = reason} = state) do
    {:reply, {:error, reason}, state}
  end

  def handle_call(:step, _from, %{world_failed: reason} = state) when not is_nil(reason) do
    {:reply, {:error, {:world_failed, reason}}, state}
  end

  def handle_call(:step, _from, %{steps: s, max_steps: m} = state) when s >= m do
    {:reply, {:done, summary(state)}, finished(state)}
  end

  def handle_call(:step, _from, state) do
    # Issue #41: the attached agent can be stopped/archived underneath us
    # (another tab, Studio Stop). That used to be a MatchError that killed the
    # Episode and leaked its world; now it is a clean `{:error, ...}` reply.
    try do
      case run_step(Map.put(state, :deadline, now_ms() + step_budget_ms())) do
        {:reply, {:done, _} = done, state} -> {:reply, done, finished(state)}
        reply -> reply
      end
    catch
      {:agent_unavailable, reason} ->
        {:reply, {:error, {:agent_unavailable, reason}}, state}

      # The agent and the world stay as they were before this step.
      {:action_failed, why} ->
        {:reply, {:error, {:action_failed, why}}, state}

      # The run is over, like a finished one: the agent is free for another.
      {:world_failed, reason} ->
        {:reply, {:error, {:world_failed, reason}}, finished(%{state | world_failed: reason})}
    end
  end

  def handle_call(:inspect_state, _from, state) do
    {:reply, summary(state), state}
  end

  # Terse view for the nav chip (issue #92): five scalars, no world history,
  # policy posteriors or step history (the full summary is megabytes).
  def handle_call(:brief, _from, state) do
    brief = %{
      agent_id: state.agent.state.agent_id,
      steps: state.steps,
      max_steps: state.max_steps,
      terminal?:
        state.steps >= state.max_steps or WorldPlane.WorldRegistry.terminal?(state.world_pid)
    }

    {:reply, brief, state}
  end

  # Issue #23: an attached/supervised agent lives in its AgentServer (shared
  # with Glass, other tabs); rebuilding the local struct would NOT reset it
  # (the next step re-reads the live agent). It begins a new episode there, and
  # the answer says that what it learned was kept.
  def handle_call(:reset, _from, %{mode: mode} = state) when mode in [:supervised, :attached] do
    # A finished run gave its agent back; it can only resume if it is still free.
    case next_episode(state) do
      {:ok, state} -> {:reply, {:ok, :learning_kept}, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  def handle_call(:reset, _from, state) do
    _ = WorldPlane.WorldRegistry.reset(state.world_pid)

    new_agent =
      ActiveInferenceAgent.fresh(
        state.agent.state.agent_id,
        state.agent.state.bundle,
        state.agent.state.blanket,
        goal_idx: state.agent.state.goal_idx
      )

    {:reply, :ok, %{resumed(state) | agent: new_agent, steps: 0, history: []}}
  end

  # Multi-episode loop: the next episode in the same maze. The bundle (incl. any
  # Dirichlet-updated A or B) is kept; this is the hinge that makes the "Run again"
  # feature show cross-episode learning.
  def handle_call(:reset_world, _from, state) do
    case next_episode(state) do
      {:ok, state} -> {:reply, :ok, state}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
      {:error, _} = err -> {:reply, err, state}
    end
  end

  # Issue #41/#23: when the world or the attached AgentServer dies, the Episode
  # can never step again -- stop it (releasing the lease, the world and the
  # registry name) instead of lingering half-alive.
  @impl true
  def handle_info({:DOWN, _ref, :process, pid, reason}, state) do
    if pid == state.world_pid or pid == state.agent_pid do
      # A supervised agent that died is restarted by its (permanent) supervisor under a
      # NEW pid; terminate/2 would stop the dead one and miss it (issue #274).
      if pid == state.agent_pid and state.mode == :supervised,
        do: reap_restarted_agent(state.agent_id, pid)

      {:stop, :normal, state}
    else
      _ = reason
      {:noreply, state}
    end
  end

  # `resumed/1` may have raced with an already delivered message.
  def handle_info(:expire, %{expire_timer: nil} = state), do: {:noreply, state}
  def handle_info(:expire, state), do: {:stop, :normal, state}

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    # The registry drops a dead process's entries a moment later; without this, a new run
    # started right after Stop or Detach could be refused as "already attached".
    if state.mode == :attached,
      do: Registry.unregister(WorkbenchWeb.Episode.Leases, state.agent_id)

    # Issue #23: Engine ignores a :normal exit from its linked Episode, so the
    # Episode stops its own world explicitly -- and the agent it started itself.
    release(%{
      world_pid: state.world_pid,
      agent_pid: if(state.mode == :supervised, do: state.agent_pid),
      agent_id: if(state.mode == :supervised, do: state.agent_id)
    })

    # A pure agent lives inside this process, so it ends here. Labs and /world list
    # theirs in the live directory; without this they stayed "live" in Glass for good.
    if state.mode == :pure, do: detach_live(state.agent_id)
  end

  defp detach_live(agent_id) do
    WorldModels.AgentRegistry.detach_live(agent_id)
  catch
    _, _ -> :ok
  end

  # Wait (briefly) for the supervisor's replacement of the dead agent and stop it by id.
  defp reap_restarted_agent(agent_id, dead_pid, tries \\ 40) do
    case Runtime.whereis(agent_id) do
      pid when is_pid(pid) and pid != dead_pid ->
        Runtime.stop_agent(agent_id)

      _ when tries > 0 ->
        receive do
        after
          10 -> reap_restarted_agent(agent_id, dead_pid, tries - 1)
        end

      _ ->
        :ok
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  # World and agent start over together. If one of them does not, they no longer agree on
  # where the agent is (one that answered too late may still begin its episode), so the run
  # is over until a reset succeeds, as after a failed world (issue #320).
  defp next_episode(state) do
    with :ok <- take_lease(state.mode, state.agent_id) do
      with :ok <- reset_world_process(state), {:ok, state} <- begin_episode(state) do
        {:ok, %{resumed(state) | steps: 0, history: []}}
      else
        {:error, {:world_failed, why} = reason} ->
          {:error, reason, finished(%{state | world_failed: why})}

        {:error, reason} ->
          {:error, reason, finished(%{state | world_failed: reason})}
      end
    end
  end

  # A world is somebody's module; see `world!/1`.
  defp reset_world_process(state) do
    with {:error, reason} <- WorldPlane.WorldRegistry.reset(state.world_pid),
         do: {:error, {:world_failed, reason}}
  rescue
    e -> {:error, {:world_failed, {:raised, Exception.message(e)}}}
  catch
    kind, reason -> {:error, {:world_failed, {kind, reason}}}
  end

  defp begin_episode(%{mode: :pure} = state) do
    {agent, _} =
      pure!(
        Map.put(state, :deadline, now_ms() + step_budget_ms()),
        state.agent,
        BeginEpisode,
        %{}
      )

    {:ok, %{state | agent: agent}}
  catch
    {:action_failed, why} -> {:error, {:agent_unavailable, why}}
  end

  defp begin_episode(state) do
    runtime!(fn -> Runtime.begin_episode(state.agent_id, step_budget_ms()) end)
    # The server answers with the agent also when its action failed.
    case agent_struct!(state.agent_id) do
      %{state: %{t: -1}} = agent -> {:ok, %{state | agent: agent}}
      _ -> {:error, {:agent_unavailable, :episode_not_begun}}
    end
  catch
    {:agent_unavailable, _} = reason -> {:error, reason}
  end

  # Issue #183: what is left of this step's budget.
  defp time_left(state), do: max(state.deadline - now_ms(), 1)

  # A world is somebody's module: it may return an error (the contract allows that),
  # something else, or raise. None of those is a reason for this process to die.
  defp world!(fun) do
    result =
      try do
        fun.()
      rescue
        e -> {:error, {:raised, Exception.message(e)}}
      catch
        kind, reason -> {:error, {kind, reason}}
      end

    case result do
      %SharedContracts.ObservationPacket{} = obs -> obs
      {:ok, %SharedContracts.ObservationPacket{} = obs} -> obs
      {:error, reason} -> throw({:world_failed, reason})
      other -> throw({:world_failed, {:unexpected_reply, other}})
    end
  end

  # -- Mode-aware agent dispatch ---------------------------------------------

  defp run_step(state) do
    obs_packet = world!(fn -> WorldPlane.WorldRegistry.current_observation(state.world_pid) end)

    cond do
      obs_packet.terminal? ->
        {:reply, {:done, summary(state)}, state}

      true ->
        # Plan §8.3 — publish world.observation as soon as the obs crosses
        # the blanket into the agent plane. Runs before Perceive so Glass
        # Engine can show the causal stimulus ahead of the state update.
        maybe_publish("world.observation", state.agent, state, %{
          channels: obs_packet.channels,
          t: obs_packet.t,
          terminal?: obs_packet.terminal?
        })

        # 1. Perceive (eq. 4.13 / B.5)
        {agent1, _dirs1} = do_perceive(state, obs_packet)

        maybe_publish(
          "agent.perceived",
          agent1,
          state,
          %{
            t: agent1.state.t,
            obs_history_len: length(agent1.state.obs_history),
            # Issue #186: the posterior after perceiving, so Glass's timeline
            # scrub can reconstruct the belief vector it advertises.
            marginal_state_belief: agent1.state.marginal_state_belief
          },
          equation_id: "eq_4_13_state_belief_update"
        )

        if state.planner_mode == :none,
          do: perceived_only(state, agent1, obs_packet),
          else: plan_and_act(state, agent1, obs_packet)
    end
  end

  # A perception-only agent (HMM, or a recipe without a planner) chooses nothing,
  # so the world stays as it is and only the belief moves. There is no "nil
  # action" to send: that crashed the Episode on its first step (issue #37).
  defp perceived_only(state, agent, obs_packet) do
    entry = %{
      obs: obs_packet,
      action: nil,
      terminal?: false,
      policy_posterior: [],
      marginal_state_belief: agent.state.marginal_state_belief,
      f: [],
      g: []
    }

    AgentPlane.Telemetry.broadcast(agent.state.agent_id, entry)
    state = %{state | agent: agent, steps: state.steps + 1, history: state.history ++ [entry]}
    {:reply, {:ok, entry}, state}
  end

  defp plan_and_act(state, agent1, obs_packet) do
    # 2. Plan (eq. 4.14 / B.9)
    {agent2, _dirs2} = do_plan(state, agent1)

    maybe_publish(
      "agent.planned",
      agent2,
      state,
      with_upper(
        %{
          f: agent2.state.last_f,
          g: agent2.state.last_g,
          policy_posterior: agent2.state.policy_posterior,
          best_policy_index: agent2.state.last_policy_best_idx,
          chosen_action: agent2.state.last_action
        },
        agent2
      ),
      equation_id: "eq_4_14_policy_posterior"
    )

    # 3. Act — in :pure mode Episode handles the Emit directive inline;
    # in :supervised mode the real AgentServer dispatches and this
    # returns the same agent + action already taken.
    {agent3, dirs3} = do_act(state, agent2)

    emit = Enum.find(dirs3 || [], &match?(%Jido.Agent.Directive.Emit{}, &1))

    action =
      case emit do
        %Jido.Agent.Directive.Emit{signal: %{data: %{action: a}}} -> a
        _ -> agent3.state.last_action
      end

    # The Jido.Signal data already carries the full provenance tuple
    # (Phase 1); lift it verbatim into the WorldModels event.
    emit_data =
      case emit do
        %Jido.Agent.Directive.Emit{signal: %{data: data}} -> data
        _ -> %{action: action, t: state.steps, agent_id: agent3.state.agent_id}
      end

    maybe_publish("agent.action_emitted", agent3, state, emit_data,
      equation_id: "eq_4_14_policy_posterior"
    )

    action_packet =
      ActionPacket.new(%{
        t: state.steps,
        action: action,
        agent_id: agent3.state.agent_id,
        blanket: agent3.state.blanket
      })

    next_obs = world!(fn -> WorldPlane.WorldRegistry.step(state.world_pid, action_packet) end)

    # Lego-uplift Phase Ω — run any extra learner/maintainer actions
    # from the spec after Act. L4's Dirichlet learners live here:
    # they update α_A / α_B on the live bundle using the step's
    # (obs, action, new belief) triple so the agent can adjust its
    # world model online.
    agent_after_extras = apply_extras(state, agent3)

    entry =
      with_upper(
        %{
          obs: obs_packet,
          action: action,
          terminal?: next_obs.terminal?,
          policy_posterior: agent3.state.policy_posterior,
          marginal_state_belief: agent3.state.marginal_state_belief,
          f: agent3.state.last_f,
          g: agent3.state.last_g
        },
        agent3
      )

    AgentPlane.Telemetry.broadcast(agent3.state.agent_id, entry)

    if next_obs.terminal? do
      maybe_publish("world.terminal", agent3, state, %{
        t: next_obs.t,
        pos: WorldPlane.WorldRegistry.peek(state.world_pid).pos
      })
    end

    new_state = %{
      state
      | agent: agent_after_extras,
        steps: state.steps + 1,
        history: state.history ++ [entry]
    }

    reply =
      if next_obs.terminal? do
        {:done, summary(new_state)}
      else
        {:ok, entry}
      end

    {:reply, reply, new_state}
  end

  # A two-level agent's upper state (its message, and whether its upper level stepped
  # this tick) goes with the step; a one-level agent's entries are as they were.
  defp with_upper(map, agent) do
    case Map.get(agent.state, :upper) do
      nil -> map
      upper -> Map.put(map, :upper, upper)
    end
  end

  # Plan §12 Phase 3 — in `:pure` mode the Episode IS the runtime (cmd/2 on
  # a pure struct). In `:supervised` mode the real Jido.AgentServer is
  # driving the agent; we send signals and pull the updated state.
  defp do_perceive(%{mode: :pure} = state, obs) do
    pure!(state, state.agent, Perceive, Map.put(state.perceive_params, :observation, obs))
  end

  defp do_perceive(%{mode: mode} = state, obs) when mode in [:supervised, :attached] do
    live!(state, Perceive, fn ->
      Runtime.perceive(state.agent_id, obs, state.perceive_params, time_left(state))
    end)

    {agent_struct!(state.agent_id), nil}
  end

  defp do_plan(%{mode: :pure, planner_mode: :sophisticated} = st, agent1) do
    # Lego-uplift Phase Ω — honour the SpecCompiler's planner choice.
    # Deep-horizon / beam-pruned policy search replaces the naïve
    # one-step softmax when the spec topology wires a
    # `sophisticated_planner` node. Its horizon / tree_policy / beam_width /
    # discount come from the compiled spec (`planner_params`, issue #9); any
    # that are absent fall back to the action's schema defaults.
    pure!(st, agent1, SophisticatedPlan, Map.get(st, :planner_params, %{}))
  end

  # A two-level agent: the upper level's step when due, then Plan. The only parameter is
  # `:message` (who sets the lower level's region preference; the experiment's arms).
  defp do_plan(%{mode: :pure, planner_mode: :hierarchical} = st, agent1) do
    pure!(st, agent1, HierarchicalPlan, hierarchical_params(st))
  end

  defp do_plan(%{mode: :pure, planner_mode: :none}, agent1) do
    # HMM / perception-only specs don't plan — return the agent unchanged
    # so Perceive → Act fires with the agent's last action still nil
    # (Act will no-op when last_action is nil).
    {agent1, []}
  end

  defp do_plan(%{mode: :pure} = state, agent1), do: pure!(state, agent1, Plan, %{})

  # Issue #153: supervised/attached episodes honour the spec's planner too (they
  # used to always send the naive `active_inference.plan` signal).
  defp do_plan(%{mode: mode, planner_mode: :sophisticated} = state, _agent1)
       when mode in [:supervised, :attached] do
    live!(state, SophisticatedPlan, fn ->
      Runtime.sophisticated_plan(state.agent_id, state.planner_params, time_left(state))
    end)

    {agent_struct!(state.agent_id), nil}
  end

  defp do_plan(%{mode: mode, planner_mode: :hierarchical} = state, _agent1)
       when mode in [:supervised, :attached] do
    live!(state, HierarchicalPlan, fn ->
      Runtime.hierarchical_plan(state.agent_id, hierarchical_params(state), time_left(state))
    end)

    {agent_struct!(state.agent_id), nil}
  end

  defp do_plan(%{mode: mode, planner_mode: :none} = state, _agent1)
       when mode in [:supervised, :attached] do
    {agent_struct!(state.agent_id), []}
  end

  defp do_plan(%{mode: mode} = state, _agent1) when mode in [:supervised, :attached] do
    live!(state, Plan, fn -> Runtime.plan(state.agent_id, time_left(state)) end)
    {agent_struct!(state.agent_id), nil}
  end

  defp hierarchical_params(state),
    do: state |> Map.get(:planner_params, %{}) |> Map.take([:message])

  defp do_act(%{mode: :pure} = state, agent2), do: pure!(state, agent2, Act, %{})

  defp do_act(%{mode: mode} = state, _agent2) when mode in [:supervised, :attached] do
    live!(state, Act, fn -> Runtime.act(state.agent_id, time_left(state)) end)
    # The AgentServer dispatched the Emit directive itself; we don't replay it.
    {agent_struct!(state.agent_id), []}
  end

  # `cmd/2` reports a failed or timed-out action as an Error directive and returns
  # the agent unchanged. Carrying on would act without a plan, or repeat the last
  # action as if it had just been chosen. Each action gets what is left of the step's
  # budget and no second try: Jido repeats a timed-out action, which doubled the limit.
  defp pure!(state, agent, action, params) do
    opts = [timeout: time_left(state), max_retries: 0]
    {_, dirs} = result = ActiveInferenceAgent.cmd(agent, {action, params, %{}, opts})

    case Enum.find(List.wrap(dirs), &match?(%Jido.Agent.Directive.Error{}, &1)) do
      nil -> result
      %{error: error} -> throw({:action_failed, describe_failure(state, action, error)})
    end
  end

  defp describe_failure(state, action, error) do
    name = action |> Module.split() |> List.last()

    if time_left(state) <= 1 do
      "#{name} did not finish within #{div(step_budget_ms(), 1000)} s. " <>
        "Choose a smaller world, horizon or policy depth, or the beam planner."
    else
      "#{name}: #{error |> HaltOnError.explain() |> String.slice(0, 300)}"
    end
  end

  # The same for an agent in its AgentServer (issue #107): the world must not move on an
  # action left over from the last step. After a failed Perceive, agent and world are as
  # they were. Once it has perceived, the agent is one observation ahead of the world and
  # only a reset brings them together again (issue #320).
  defp live!(state, action, fun) do
    runtime!(fun)
  catch
    {:agent_unavailable, {:error, %{__exception__: true} = error}} ->
      why = describe_failure(state, action, error)

      if action == Perceive,
        do: throw({:action_failed, why}),
        else: throw({:world_failed, {:agent_is_one_step_ahead, why}})
  end

  # Runtime calls into the AgentServer can fail (agent stopped, call timed
  # out). Turn every failure into a throw that `handle_call(:step, ...)` maps
  # to `{:error, {:agent_unavailable, reason}}`.
  defp runtime!(fun) do
    case fun.() do
      {:ok, _} = ok -> ok
      {:ok, _, _} = ok -> ok
      other -> throw({:agent_unavailable, other})
    end
  catch
    :exit, reason -> throw({:agent_unavailable, {:exit, reason}})
  end

  defp agent_struct!(agent_id) do
    case Runtime.state(agent_id) do
      {:ok, %Jido.AgentServer.State{agent: agent}} -> agent
      other -> throw({:agent_unavailable, other})
    end
  catch
    :exit, reason -> throw({:agent_unavailable, {:exit, reason}})
  end

  # Lego-uplift Phase Ω — run the post-Act extra_actions (Dirichlet
  # learners for L4). Each module is expected to be a `Jido.Action` with
  # a run/2 returning `{:ok, %{bundle: updated_bundle}}` (see
  # `AgentPlane.Actions.DirichletUpdateA` / `...B`). We fold the
  # returned bundle into the agent's state so subsequent steps see the
  # updated A / B. No-ops when `extra_actions == []`. The world has moved by
  # then, so a learner that fails does not undo the step: the model stays as
  # it was, and the log says so.
  defp apply_extras(%{extra_actions: []}, agent), do: agent

  defp apply_extras(%{mode: :pure, extra_actions: modules} = state, agent) do
    Enum.reduce(modules, agent, fn mod, a ->
      case ActiveInferenceAgent.run_chain(a, [{mod, Map.get(state.learner_params, mod, %{})}]) do
        {next_agent, _dirs, :ok} -> next_agent
        {same_agent, _dirs, {:halted, %{error: error}}} -> learner_failed(mod, error, same_agent)
      end
    end)
  end

  # Issue #23: learners also run in supervised/attached mode, through the
  # AgentServer's signal routes; the updated agent is re-read from the server.
  defp apply_extras(%{mode: mode, extra_actions: modules} = state, _agent)
       when mode in [:supervised, :attached] do
    Enum.each(modules, fn mod ->
      params = Map.get(state.learner_params, mod, %{})

      runtime!(fn ->
        case Runtime.learn(state.agent_id, mod, params, time_left(state)) do
          {:error, %{__exception__: true} = error} -> learner_failed(mod, error, {:ok, nil})
          reply -> reply
        end
      end)
    end)

    agent_struct!(state.agent_id)
  end

  defp learner_failed(mod, error, result) do
    Logger.warning("[episode] #{inspect(mod)} learned nothing: #{HaltOnError.explain(error)}")
    result
  end

  # -- Event publishing -------------------------------------------------------

  # Plan §8.2 / §8.3 — assemble the full provenance tuple from live agent
  # state + episode context and push through EventLog (persist) + Bus
  # (broadcast). No-op when the event log isn't running (test env).
  defp maybe_publish(type, agent, state, data, opts \\ []) do
    if Bus.running?() do
      event =
        Event.new(%{
          type: type,
          provenance: provenance_tuple(agent, state, opts),
          data: data
        })

      :ok = EventLog.append(event)
    end

    :ok
  end

  defp provenance_tuple(agent, state, opts) do
    %{
      agent_id: agent.state.agent_id,
      spec_id: agent.state.spec_id,
      bundle_id: agent.state.bundle_id,
      family_id: agent.state.family_id,
      world_run_id: state.world_run_id,
      equation_id: Keyword.get(opts, :equation_id),
      verification_status: agent.state.verification_status
    }
  end

  # -- Helpers ----------------------------------------------------------------

  # A cue maze's wrong arm ends the episode too, without the goal.
  defp goal_reached?(%{maze: %WorldPlane.Maze{} = maze, pos: pos}),
    do: WorldPlane.Maze.goal?(maze, pos)

  defp goal_reached?(peek), do: peek.terminal?

  defp summary(state) do
    world_peek = WorldPlane.WorldRegistry.peek(state.world_pid)

    %{
      steps: state.steps,
      max_steps: state.max_steps,
      terminal?: world_peek.terminal?,
      goal_reached?: goal_reached?(world_peek),
      world: %{
        maze: world_peek.maze,
        pos: world_peek.pos,
        history: world_peek.history
      },
      agent: %{
        agent_id: state.agent.state.agent_id,
        t: state.agent.state.t,
        policy_posterior: state.agent.state.policy_posterior,
        policies: effective_policies(state.agent.state),
        marginal_state_belief: state.agent.state.marginal_state_belief,
        best_policy_chain: Map.get(state.agent.state, :best_policy_chain, []),
        best_policy_actions: best_policy_actions(state.agent.state),
        last_action: state.agent.state.last_action,
        last_f: state.agent.state.last_f,
        # Issue #50: report-only F with exact logs, shown beside the floored one.
        last_f_exact: Map.get(state.agent.state, :last_f_exact, []),
        last_g: state.agent.state.last_g,
        bundle_dims: state.agent.state.bundle[:dims]
      },
      history: state.history
    }
  end

  defp whereis(pid) when is_pid(pid), do: pid

  defp whereis(session_id) when is_binary(session_id) do
    case Registry.lookup(WorkbenchWeb.Episode.Registry, session_id) do
      [{pid, _}] -> pid
      _ -> nil
    end
  end

  defp random_id do
    "episode-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
  end

  # Action sequence of the agent's winning policy, from
  # `state.bundle.policies[last_policy_best_idx]`. Returns [] when
  # the agent hasn't planned yet or the index is out of range.
  # Issue #154: after SophisticatedPlan re-enumerated the policies, the
  # posterior and best index refer to ITS list, not the bundle's.
  defp effective_policies(agent_state) do
    case Map.get(agent_state, :last_policies) do
      list when is_list(list) and list != [] -> list
      _ -> agent_state.bundle[:policies] || []
    end
  end

  defp best_policy_actions(agent_state) do
    idx = Map.get(agent_state, :last_policy_best_idx, 0)

    case effective_policies(agent_state) do
      list when is_list(list) and list != [] ->
        Enum.at(list, idx, []) || []

      _ ->
        []
    end
  end
end
