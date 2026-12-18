defmodule AgentPlane.Runtime do
  @moduledoc """
  Plan §11.2 — façade over `Jido.AgentServer`.

  Closes GAP-R4: agents now run as supervised processes under
  `AgentPlane.JidoInstance`, which unlocks JIDO's built-in telemetry
  (`[:jido, :agent_server, :signal, :stop]`, directive lifecycle,
   strategy events) for the Glass Engine.

  The callers (Builder, Episode in `:supervised` mode) construct a spec
  map and call `start_agent/1`; this module handles the AgentServer
  boot, seeds the provenance tuple into initial state, and drives the
  agent via real `Jido.Signal`s — not direct `cmd/2` calls.
  """

  alias AgentPlane.{ActiveInferenceAgent, JidoInstance}
  alias Jido.AgentServer
  alias Jido.Signal
  alias SharedContracts.ObservationPacket
  alias WorldModels.{AgentRegistry, Bus, Event, EventLog}

  @signal_timeout_ms 28_000

  @type spec :: %{
          required(:agent_id) => String.t(),
          required(:bundle) => map(),
          required(:blanket) => SharedContracts.Blanket.t(),
          optional(:spec_id) => String.t() | nil,
          optional(:goal_idx) => non_neg_integer()
        }

  @doc """
  Start a supervised agent from a spec.

  Returns `{:ok, agent_id, pid}`. The agent's state is pre-seeded with
  the plan §7.1 provenance tuple so every later introspection is grounded.
  """
  @spec start_agent(spec()) :: {:ok, String.t(), pid()} | {:error, term()}
  def start_agent(%{agent_id: agent_id, bundle: bundle, blanket: blanket} = spec) do
    goal_idx = Map.get(spec, :goal_idx, 0)

    agent = ActiveInferenceAgent.fresh(agent_id, bundle, blanket, goal_idx: goal_idx)

    # Emit directives carry provenance-rich signals, but the agent itself
    # has no route for "active_inference.action" (only Perceive/Plan/Act/Step).
    # Route Emit to :noop so the default self-dispatch doesn't produce
    # "No route for signal" noise. Phase 8's Glass Engine already sees these
    # emissions via Episode's explicit WorldModels.Bus publishes.
    start_opts = [agent_module: ActiveInferenceAgent, default_dispatch: {:noop, []}]

    case JidoInstance.start_agent(agent, start_opts) do
      {:ok, pid} ->
        maybe_attach_live(agent_id, bundle, pid)
        {:ok, agent_id, pid}

      {:ok, pid, _info} ->
        maybe_attach_live(agent_id, bundle, pid)
        {:ok, agent_id, pid}

      {:error, _} = err ->
        err
    end
  end

  # Plan §12 Phase 5 — register the live agent in WorldModels.AgentRegistry
  # so Glass Engine's `live_for_spec/1` lookups resolve. Attach is
  # best-effort: a bundle without a spec_id (legacy callers, pure-mode
  # tests) just skips the attach; a Mnesia-not-running environment also
  # degrades quietly rather than taking the start path down.
  defp maybe_attach_live(agent_id, bundle, pid) do
    case Map.get(bundle, :spec_id) do
      nil ->
        :ok

      spec_id when is_binary(spec_id) ->
        safe_registry(fn ->
          case AgentRegistry.attach_live(agent_id, spec_id, pid) do
            :ok -> :ok
            {:error, :unknown_spec} -> :ok
          end
        end)
    end
  end

  defp safe_registry(fun) do
    try do
      fun.()
    catch
      :exit, _ -> :ok
    end
  end

  @doc """
  Stop a supervised agent (by id or pid) and publish `agent.stopped` on
  the bus with the agent's provenance intact.
  """
  @spec stop_agent(String.t() | pid()) :: :ok
  def stop_agent(ref) do
    # Issue #40: only report `agent.stopped` when something was actually
    # running; a second stop (or a stop of an unknown id) is a silent no-op.
    running? = running?(ref)

    provenance =
      case state(ref) do
        {:ok, %{agent: %{state: s}}} ->
          %{
            agent_id: Map.get(s, :agent_id),
            spec_id: Map.get(s, :spec_id),
            bundle_id: Map.get(s, :bundle_id),
            family_id: Map.get(s, :family_id),
            verification_status: Map.get(s, :verification_status)
          }

        _ ->
          # A busy/suspended agent times out `state/1`; resolve its id from the Jido
          # registry instead so the live-directory entry is still detached (#275).
          %{agent_id: resolved_id(ref)}
      end

    _ = JidoInstance.stop_agent(resolve_ref(ref))

    # Detach the live-agent directory row (safe to call even if not attached).
    case Map.get(provenance, :agent_id) do
      nil -> :ok
      agent_id -> safe_registry(fn -> AgentRegistry.detach_live(agent_id) end)
    end

    if running? and Bus.running?() do
      event = Event.new(%{type: "agent.stopped", provenance: provenance, data: %{}})
      :ok = EventLog.append(event)
    end

    :ok
  end

  defp resolved_id(id) when is_binary(id), do: id

  defp resolved_id(pid) when is_pid(pid) do
    case Registry.keys(Jido.registry_name(JidoInstance), pid) do
      [id | _] when is_binary(id) -> id
      _ -> nil
    end
  end

  defp running?(pid) when is_pid(pid), do: Process.alive?(pid)
  defp running?(id) when is_binary(id), do: is_pid(whereis(id))

  @doc "Pid of the running `Jido.AgentServer` for `agent_id`, or nil."
  @spec whereis(String.t()) :: pid() | nil
  def whereis(agent_id) when is_binary(agent_id) do
    case Jido.whereis(JidoInstance, agent_id) do
      pid when is_pid(pid) -> pid
      _ -> nil
    end
  end

  @doc """
  Fetch the underlying `%Jido.AgentServer.State{}` for inspection.

  An agent that is gone (including the dead-but-still-registered moment while it
  terminates) or does not answer within 5 s is `{:error, :not_found | :timeout}`,
  never an exit in the caller (issues #40, #184).
  """
  @spec state(String.t() | pid()) :: {:ok, Jido.AgentServer.State.t()} | {:error, term()}
  def state(ref) do
    case resolve_ref(ref) do
      pid when is_pid(pid) -> AgentServer.state(pid)
      _not_running -> {:error, :not_found}
    end
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, _ -> {:error, :not_found}
  end

  # Plan §11.2 — Jido.AgentServer functions require a pid (or {id, registry})
  # when called outside the JidoInstance module's own helpers. We resolve
  # string ids via our named instance's registry before handing off.
  defp resolve_ref(pid) when is_pid(pid), do: pid

  defp resolve_ref(id) when is_binary(id) do
    # `Jido.whereis/2` returns `pid() | nil` (not `{:ok, pid}`).
    case Jido.whereis(JidoInstance, id) do
      pid when is_pid(pid) -> pid
      _ -> id
    end
  end

  # -- Signal-driven inference loop ------------------------------------------

  @doc """
  Send `Perceive` as a JIDO signal. Synchronous — returns the updated agent.
  """
  @spec perceive(String.t() | pid(), ObservationPacket.t()) :: {:ok, struct()} | {:error, term()}
  def perceive(ref, %ObservationPacket{} = obs), do: perceive(ref, obs, %{})

  @doc """
  Like `perceive/2` with `Perceive` action params (e.g. `%{n_iters: 8}`) and a
  timeout. See "Timeouts" above `call_signal/4`.
  """
  @spec perceive(String.t() | pid(), ObservationPacket.t(), map(), timeout()) ::
          {:ok, struct()} | {:error, term()}
  def perceive(ref, %ObservationPacket{} = obs, params, timeout \\ @signal_timeout_ms)
      when is_map(params) do
    call_signal(ref, "active_inference.perceive", Map.put(params, :observation, obs), timeout)
  end

  @doc "Send `Plan` as a JIDO signal."
  @spec plan(String.t() | pid(), timeout()) :: {:ok, struct()} | {:error, term()}
  def plan(ref, timeout \\ @signal_timeout_ms),
    do: call_signal(ref, "active_inference.plan", %{}, timeout)

  @doc """
  Send `SophisticatedPlan` as a JIDO signal (issue #153). `params` are the
  spec's planner params (`horizon`, `tree_policy`, `beam_width`, `discount`).
  """
  @spec sophisticated_plan(String.t() | pid(), map(), timeout()) ::
          {:ok, struct()} | {:error, term()}
  def sophisticated_plan(ref, params, timeout \\ @signal_timeout_ms) when is_map(params),
    do: call_signal(ref, "active_inference.sophisticated_plan", params, timeout)

  @doc """
  Send `HierarchicalPlan` as a JIDO signal: the planning step of a two-level agent
  (`AgentPlane.BundleBuilder.TwoLevel`). `params` may hold `:message`
  (see `AgentPlane.Actions.HierarchicalPlan`).
  """
  @spec hierarchical_plan(String.t() | pid(), map(), timeout()) ::
          {:ok, struct()} | {:error, term()}
  def hierarchical_plan(ref, params, timeout \\ @signal_timeout_ms) when is_map(params),
    do: call_signal(ref, "active_inference.hierarchical_plan", params, timeout)

  @doc """
  Run a post-Act learner (`DirichletUpdateA` / `DirichletUpdateB`) on the live
  agent through its signal route (issue #23). Other modules are rejected.
  """
  @spec learn(String.t() | pid(), module()) :: {:ok, struct()} | {:error, term()}
  def learn(ref, mod), do: learn(ref, mod, %{})

  @doc "Like `learn/2` with the learner's params (`prior_concentration`, `learning_rate`)."
  @spec learn(String.t() | pid(), module(), map(), timeout()) ::
          {:ok, struct()} | {:error, term()}
  def learn(ref, mod, params, timeout \\ @signal_timeout_ms)

  def learn(ref, AgentPlane.Actions.DirichletUpdateA, params, timeout) when is_map(params),
    do: call_signal(ref, "active_inference.dirichlet_update_a", params, timeout)

  def learn(ref, AgentPlane.Actions.DirichletUpdateB, params, timeout) when is_map(params),
    do: call_signal(ref, "active_inference.dirichlet_update_b", params, timeout)

  def learn(_ref, mod, _params, _timeout), do: {:error, {:unsupported_learner, mod}}

  @doc """
  Tell the live agent that its world is back at the start (`BeginEpisode`): its state
  belief returns to D, what it has learned is kept.
  """
  @spec begin_episode(String.t() | pid(), timeout()) :: {:ok, struct()} | {:error, term()}
  def begin_episode(ref, timeout \\ @signal_timeout_ms),
    do: call_signal(ref, "active_inference.begin_episode", %{}, timeout)

  @doc "Send `Act` as a JIDO signal. Returns the updated agent + the action chosen."
  @spec act(String.t() | pid(), timeout()) :: {:ok, struct(), atom()} | {:error, term()}
  def act(ref, timeout \\ @signal_timeout_ms) do
    with {:ok, agent} <- call_signal(ref, "active_inference.act", %{}, timeout),
         do: {:ok, agent, agent.state.last_action}
  end

  # Timeouts (issue #183): `AgentServer.call/2` gives up after 5 s, which killed
  # every deep-horizon step although the Episode allows 30 s. The default here
  # suits a direct caller; an Episode passes what is left of its step budget.
  # A timeout EXITS the caller (the agent keeps computing), as with any call.
  defp call_signal(ref, type, data, timeout) do
    signal =
      Signal.new!(%{
        type: type,
        source: signal_source(ref),
        data: data
      })

    # Issues #29 item 4 and #107: when an action fails, Jido logs the error, drops the
    # directive and still answers `{:ok, agent}`. Report the failure, so that a caller
    # does not act on an observation the agent refused.
    with {:ok, agent} <- AgentServer.call(resolve_ref(ref), signal, timeout) do
      case ActiveInferenceAgent.strategy_snapshot(agent) do
        %{status: :failure, result: error} -> {:error, error}
        _ -> {:ok, agent}
      end
    end
  end

  defp signal_source(ref) when is_binary(ref), do: "/runtime/" <> ref
  defp signal_source(_), do: "/runtime"

  # -- Studio S4: tracked lifecycle ------------------------------------------
  # These wrappers extend start/stop with `AgentPlane.Instances` writes so
  # /studio can surface state badges and lifecycle controls.  They are
  # additive: the untracked `start_agent/1` + `stop_agent/1` above are
  # unchanged so Labs / Builder / existing Episode modes keep working.

  alias AgentPlane.Instance
  alias AgentPlane.Instances

  @doc """
  Start an agent and register it in `AgentPlane.Instances` with state
  `:live`.  Returns `{:ok, Instance.t(), pid()}`.

  Required lifecycle_opts:

    * `:source` -- one of `:builder | :studio | :labs | :cookbook`
    * `:name` -- user-editable display name (optional; falls back to agent_id)
    * `:recipe_slug` -- optional cookbook slug for provenance
    * `:world_id` -- the world the bundle was sized for, so Restart can rebuild
      the same geometry (issue #184)
  """
  @spec start_tracked_agent(spec(), keyword()) ::
          {:ok, Instance.t(), pid()} | {:error, term()}
  def start_tracked_agent(%{agent_id: agent_id} = spec, lifecycle_opts \\ []) do
    case start_agent(spec) do
      {:ok, ^agent_id, pid} ->
        created =
          try do
            Instances.create(
              agent_id: agent_id,
              spec_id: Map.get(spec, :spec_id) || Map.get(spec.bundle, :spec_id) || "",
              source: Keyword.get(lifecycle_opts, :source, :studio),
              recipe_slug: Keyword.get(lifecycle_opts, :recipe_slug),
              world_id: Keyword.get(lifecycle_opts, :world_id),
              pid: pid,
              state: :live,
              name: Keyword.get(lifecycle_opts, :name) || agent_id
            )
          catch
            :exit, reason -> {:error, {:exit, reason}}
          end

        case created do
          {:ok, instance} ->
            {:ok, instance, pid}

          {:error, _} = err ->
            # Do not orphan the process we just started (issue #29 item 14).
            _ = stop_agent(agent_id)
            err
        end

      err ->
        err
    end
  end

  @doc """
  Stop a tracked agent: stops the `Jido.AgentServer` and transitions the
  Instance row to `:stopped`.  Idempotent.
  """
  @spec stop_tracked(String.t()) :: {:ok, Instance.t()} | {:error, term()}
  def stop_tracked(agent_id) when is_binary(agent_id) do
    locked(agent_id, fn ->
      _ = stop_agent(agent_id)

      case Instances.get(agent_id) do
        {:ok, %Instance{state: :live}} -> Instances.transition(agent_id, :stopped, pid: nil)
        # stopped / archived / trashed rows keep their state: stopping must not
        # restore a soft-deleted agent (issue #29 item 14).
        {:ok, %Instance{} = i} -> {:ok, i}
        :error -> {:error, :not_found}
      end
    end)
  end

  @doc """
  Archive a tracked agent.  Stops the process if live, then transitions
  to `:archived`.  Idempotent.
  """
  @spec archive(String.t()) :: {:ok, Instance.t()} | {:error, term()}
  def archive(agent_id) when is_binary(agent_id) do
    locked(agent_id, fn ->
      case Instances.get(agent_id) do
        {:ok, %Instance{state: :live}} ->
          _ = stop_agent(agent_id)
          Instances.transition(agent_id, :stopped, pid: nil)
          Instances.transition(agent_id, :archived, pid: nil)

        {:ok, %Instance{state: :stopped}} ->
          Instances.transition(agent_id, :archived, pid: nil)

        {:ok, %Instance{state: :archived} = i} ->
          {:ok, i}

        {:ok, %Instance{state: :trashed}} ->
          Instances.transition(agent_id, :archived, pid: nil)

        :error ->
          {:error, :not_found}
      end
    end)
  end

  @doc """
  Soft-delete a tracked agent (move to trash).  Stops the process if live.
  Can be called from any non-trashed state.  Idempotent on trashed rows.
  """
  @spec trash(String.t()) :: {:ok, Instance.t()} | {:error, term()}
  def trash(agent_id) when is_binary(agent_id) do
    locked(agent_id, fn ->
      case Instances.get(agent_id) do
        {:ok, %Instance{state: :live}} ->
          _ = stop_agent(agent_id)
          Instances.transition(agent_id, :stopped, pid: nil)
          Instances.transition(agent_id, :trashed, pid: nil)

        {:ok, %Instance{state: :stopped}} ->
          Instances.transition(agent_id, :trashed, pid: nil)

        {:ok, %Instance{state: :archived}} ->
          Instances.transition(agent_id, :trashed, pid: nil)

        {:ok, %Instance{state: :trashed} = i} ->
          {:ok, i}

        :error ->
          {:error, :not_found}
      end
    end)
  end

  @doc """
  Restore a trashed or archived agent to `:stopped`.  The caller can then
  optionally call `restart_tracked/1` to re-boot a live process with the
  same spec.  Idempotent on `:stopped`.
  """
  @spec restore(String.t()) :: {:ok, Instance.t()} | {:error, term()}
  def restore(agent_id) when is_binary(agent_id) do
    locked(agent_id, fn ->
      case Instances.get(agent_id) do
        {:ok, %Instance{state: :trashed}} -> Instances.transition(agent_id, :stopped)
        {:ok, %Instance{state: :archived}} -> Instances.transition(agent_id, :stopped)
        {:ok, %Instance{state: :stopped} = i} -> {:ok, i}
        {:ok, _} -> {:error, :invalid_transition}
        :error -> {:error, :not_found}
      end
    end)
  end

  @doc """
  Re-boot a stopped tracked agent.

  Specs store Topology, not a bundle, so the caller passes a freshly
  compiled bundle (via `WorkbenchWeb.SpecCompiler.compile/3`).  This
  keeps agent_plane free of the workbench_web dependency.

  Required keys in `opts`:

    * `:bundle`  -- the compiled bundle map.
    * `:blanket` -- `SharedContracts.Blanket.t()`; defaults to `maze_default/0`.
    * `:goal_idx` -- integer; defaults to `bundle.dims.n_states - 1`.
  """
  @spec restart_tracked(String.t(), keyword()) :: {:ok, Instance.t(), pid()} | {:error, term()}
  def restart_tracked(agent_id, opts \\ []) when is_binary(agent_id) do
    locked(agent_id, fn -> do_restart(agent_id, opts) end)
  end

  defp do_restart(agent_id, opts) do
    bundle = Keyword.get(opts, :bundle)
    blanket = Keyword.get(opts, :blanket, SharedContracts.Blanket.maze_default())

    with {:ok, %Instance{state: :stopped, spec_id: spec_id}} <- Instances.get(agent_id),
         true <- is_map(bundle) or {:error, :bundle_required},
         goal_idx =
           Keyword.get(opts, :goal_idx, get_in(bundle, [:dims, :n_states]) |> default_goal()),
         {:ok, ^agent_id, pid} <-
           start_agent(%{
             agent_id: agent_id,
             spec_id: spec_id,
             bundle: bundle,
             blanket: blanket,
             goal_idx: goal_idx
           }) do
      case Instances.transition(agent_id, :live, pid: pid) do
        {:ok, updated} ->
          {:ok, updated, pid}

        {:error, _} = e ->
          # The row moved on (should not happen under the lock): don't leave
          # an untracked live server behind.
          _ = stop_agent(agent_id)
          e
      end
    else
      {:ok, %Instance{state: s}} -> {:error, {:invalid_state, s}}
      :error -> {:error, :unknown_spec}
      {:error, _} = e -> e
      other -> {:error, other}
    end
  end

  # Issue #40: lifecycle changes for one agent are serialised (restart vs
  # archive, stop vs trash ...). A second caller waits briefly, then gets an
  # explicit `{:error, :busy}` instead of interleaving.
  defp locked(agent_id, fun) do
    case :global.trans({{__MODULE__, agent_id}, self()}, fun, [node()], 20) do
      :aborted -> {:error, :busy}
      result -> result
    end
  end

  defp default_goal(nil), do: 0
  defp default_goal(n) when is_integer(n) and n > 0, do: n - 1
  defp default_goal(_), do: 0
end
