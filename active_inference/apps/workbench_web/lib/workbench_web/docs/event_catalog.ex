defmodule WorkbenchWeb.Docs.EventCatalog do
  @moduledoc """
  Declarative catalog of the event types the system emits (a test compares the
  telemetry entries and the `agent.stopped` / `spec.saved` names with the code).

  Sources (code-cited):
    * `AgentPlane.Telemetry.Bus.@events` — 10 telemetry event names (9 Jido + the DiscreteTime `:stop` span)
      (`../../agent_plane/lib/agent_plane/telemetry/bus.ex:20-32`)
    * `WorkbenchWeb.Episode` publishes `world.observation`,
      `agent.perceived`, `agent.planned`, `agent.action_emitted`,
      `world.terminal` via `WorldModels.Bus.broadcast/1`.
    * `AgentPlane.Actions.Act` emits a `Jido.Signal` of type
      `"active_inference.action"` via `Jido.Agent.Directive.Emit`.

  If the list drifts from source, the authority is the source — update
  this file.
  """

  @type event_entry :: %{
          kind: :telemetry | :event_log | :jido_signal | :jido_directive,
          name: String.t(),
          emitter: String.t(),
          file: String.t(),
          purpose: String.t(),
          payload: String.t()
        }

  @entries [
    %{
      kind: :telemetry,
      name: "[:active_inference_core, :discrete_time, :call, :stop]",
      emitter: "ActiveInferenceCore.DiscreteTime",
      file: "apps/active_inference_core/lib/active_inference_core/discrete_time.ex:60",
      purpose:
        "Pure-math span for public DiscreteTime calls. Only `:stop` is subscribed and re-emitted as an \"equation.evaluated\" event (`:start`/`:exception` are not forwarded).",
      payload: "measurements: %{duration: native} (on :stop); metadata: %{fn: atom, arity: int}"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent_server, :signal, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex:20",
      purpose:
        "Jido.AgentServer signal lifecycle. Re-emitted as \"runtime.jido.agent_server.signal.*\".",
      payload: "per Jido framework; propagated agent_id, jido_trace_id, jido_span_id"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent_server, :directive, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex:23",
      purpose:
        "Jido.AgentServer directive lifecycle. Re-emitted as \"runtime.jido.agent_server.directive.*\".",
      payload: "per Jido framework"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent, :cmd, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex:26",
      purpose: "Jido.Agent cmd/2 lifecycle. Re-emitted as \"runtime.jido.agent.cmd.*\".",
      payload: "per Jido framework"
    },
    %{
      kind: :event_log,
      name: "equation.evaluated",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose:
        "Durable record of DiscreteTime math calls. By default ONE event per equation per agent step (spans are aggregated per {fn, arity}; `count` is the number of calls folded in). `config :agent_plane, :equation_telemetry, mode: :full` emits per-call events. Carries `equation_id` in its provenance.",
      payload:
        "%{module: String.t, fn_name: atom, arity: int, count: int, aggregated: boolean, duration_native: int, duration_us: int, max_duration_us: int}"
    },
    %{
      kind: :event_log,
      name: "runtime.jido.agent_server.signal.(start|stop|exception)",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose: "Durable Jido signal lifecycle events.",
      payload: "%{trace_id, span_id, duration_us, signal_type}"
    },
    %{
      kind: :event_log,
      name: "runtime.jido.agent_server.directive.(start|stop|exception)",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose: "Durable Jido directive lifecycle events.",
      payload: "%{trace_id, span_id, duration_us, directive_type}"
    },
    %{
      kind: :event_log,
      name: "runtime.jido.agent.cmd.(start|stop|exception)",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose: "Durable Jido cmd lifecycle events.",
      payload: "%{trace_id, span_id, duration_us, action}"
    },
    %{
      kind: :event_log,
      name: "world.observation",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose:
        "Observation packet emitted from engine at initial mount + after each apply_action.",
      payload: "ObservationPacket serialisation"
    },
    %{
      kind: :event_log,
      name: "agent.perceived",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Post-Perceive belief update summary.",
      payload: "%{state_beliefs, marginal_state_belief, t}"
    },
    %{
      kind: :event_log,
      name: "agent.planned",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Post-Plan F, G, and policy posterior.",
      payload:
        "%{f: [float], g: [float], policy_posterior: [float], best_policy_index: int}; " <>
          "for a two-level agent also upper: the upper level's state (its message, and whether it stepped)"
    },
    %{
      kind: :event_log,
      name: "agent.action_emitted",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Action chosen and dispatched to the world.",
      payload: "ActionPacket serialisation"
    },
    %{
      kind: :event_log,
      name: "world.terminal",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Terminal observation reached.",
      payload: "%{t: int, pos: {col, row}}"
    },
    %{
      kind: :event_log,
      name: "agent.stopped",
      emitter: "AgentPlane.Runtime.stop/1",
      file: "apps/agent_plane/lib/agent_plane/runtime.ex",
      purpose: "A supervised agent was actually stopped.",
      payload: "%{} (provenance carries the agent identity)"
    },
    %{
      kind: :event_log,
      name: "spec.saved",
      emitter: "WorkbenchWeb.BuilderLive.Compose",
      file: "apps/workbench_web/lib/workbench_web/live/builder_live/compose.ex",
      purpose: "A spec was registered from the builder.",
      payload: "%{hash: String.t()}"
    },
    %{
      kind: :jido_signal,
      name: "active_inference.action",
      emitter: "AgentPlane.Actions.Act",
      file: "apps/agent_plane/lib/agent_plane/actions/act.ex",
      purpose:
        "Jido.Signal carrying the chosen ActionPacket + F / G / policy posterior for observability.",
      payload: "%{action, f, g, policy_posterior, best_policy_chain}"
    },
    %{
      kind: :jido_directive,
      name: "Jido.Agent.Directive.Emit",
      emitter: "AgentPlane.Actions.Act",
      file: "apps/agent_plane/lib/agent_plane/actions/act.ex",
      purpose: "Directive that dispatches the action signal via the AgentServer.",
      payload: "{Directive.Emit, signal}"
    }
  ]

  @doc "Every event the system emits, with emitter + payload + file."
  @spec all() :: [event_entry()]
  def all, do: @entries

  @doc "Filter by kind (`:telemetry | :event_log | :jido_signal | :jido_directive`)."
  @spec by_kind(atom()) :: [event_entry()]
  def by_kind(kind), do: Enum.filter(@entries, &(&1.kind == kind))
end
