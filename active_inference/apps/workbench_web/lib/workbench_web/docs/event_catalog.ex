defmodule WorkbenchWeb.Docs.EventCatalog do
  @moduledoc """
  Declarative catalog of the event types the system emits (a test compares the
  telemetry entries and the `agent.stopped` / `spec.saved` names with the code).

  Each `payload` starts with a `%{key: type, ...}` naming the keys every
  such event carries; keys that only some events carry follow after a `;` as
  `key:`. `issue_112_equation_event_catalog_test.exs` emits each event for
  real and compares its keys with this text in both directions.

  Sources (code-cited):
    * `AgentPlane.Telemetry.Bus.@events` — 10 telemetry event names (9 Jido + the DiscreteTime `:stop` span)
      (`../../agent_plane/lib/agent_plane/telemetry/bus.ex`)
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

  # The `data` of every `runtime.*` event (`AgentPlane.Telemetry.Bus.handle/4`).
  @runtime_payload "%{measurements: map, metadata: map}; measurements are Jido's own " <>
                     "(system_time on :start, duration on :stop/:exception); metadata keeps only the keys " <>
                     "Bus.safe_meta/1 lets through: agent_id:, agent_module:, signal_type:, jido_instance:, " <>
                     "action:, directive_types:, jido_trace_id:, jido_span_id:, jido_parent_span_id:, " <>
                     "jido_causation_id:, duration:, directive_count:; the trace and span ids also go to the " <>
                     "event's provenance (agent_id, trace_id, span_id)"

  @entries [
    %{
      kind: :telemetry,
      name: "[:active_inference_core, :discrete_time, :call, :stop]",
      emitter: "ActiveInferenceCore.DiscreteTime",
      file: "apps/active_inference_core/lib/active_inference_core/discrete_time.ex (with_span/4)",
      purpose:
        "Pure-math span for public DiscreteTime calls. Only `:stop` is subscribed and re-emitted as an \"equation.evaluated\" event (`:start`/`:exception` are not forwarded).",
      payload:
        "measurements: %{duration: native, monotonic_time: native}; " <>
          "metadata: %{fn: atom, arity: int, telemetry_span_context: reference}; " <>
          "a call that takes a bundle also puts provenance: %{bundle_id, spec_id, family_id, verification_status} in the metadata"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent_server, :signal, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex (@events)",
      purpose:
        "Jido.AgentServer signal lifecycle. Re-emitted as \"runtime.jido.agent_server.signal.*\".",
      payload: "per Jido framework; propagated agent_id, jido_trace_id, jido_span_id"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent_server, :directive, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex (@events)",
      purpose:
        "Jido.AgentServer directive lifecycle. Re-emitted as \"runtime.jido.agent_server.directive.*\".",
      payload: "per Jido framework"
    },
    %{
      kind: :telemetry,
      name: "[:jido, :agent, :cmd, :start|:stop|:exception]",
      emitter: "Jido framework",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex (@events)",
      purpose:
        "Jido.Agent cmd/2 lifecycle. Re-emitted as \"runtime.jido.agent.cmd.*\". Jido 2.2.0 documents these events (`Jido.Telemetry`) but no Jido code emits them, so none occur today; the Bus subscribes so they are recorded if Jido starts emitting them.",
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
      payload: @runtime_payload
    },
    %{
      kind: :event_log,
      name: "runtime.jido.agent_server.directive.(start|stop|exception)",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose: "Durable Jido directive lifecycle events.",
      payload: @runtime_payload
    },
    %{
      kind: :event_log,
      name: "runtime.jido.agent.cmd.(start|stop|exception)",
      emitter: "AgentPlane.Telemetry.Bus",
      file: "apps/agent_plane/lib/agent_plane/telemetry/bus.ex",
      purpose: "Durable Jido cmd lifecycle events (none occur with Jido 2.2.0, see above).",
      payload: @runtime_payload
    },
    %{
      kind: :event_log,
      name: "world.observation",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose:
        "Observation packet emitted from engine at initial mount + after each apply_action.",
      payload:
        "%{channels: map, t: int, terminal?: boolean} (from the ObservationPacket; channels maps channel => value)"
    },
    %{
      kind: :event_log,
      name: "agent.perceived",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Post-Perceive belief update summary.",
      payload: "%{t: int, obs_history_len: int, marginal_state_belief: [float]}"
    },
    %{
      kind: :event_log,
      name: "agent.planned",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Post-Plan F, G, and policy posterior.",
      payload:
        "%{f: [float], g: [float], policy_posterior: [float], best_policy_index: int, chosen_action: atom}; " <>
          "for a two-level agent also upper: the upper level's state (its message, and whether it stepped)"
    },
    %{
      kind: :event_log,
      name: "agent.action_emitted",
      emitter: "WorkbenchWeb.Episode",
      file: "apps/workbench_web/lib/workbench_web/episode.ex",
      purpose: "Action chosen and dispatched to the world.",
      payload:
        "%{action: atom, t: int, agent_id: String.t()}; in :pure mode the Act signal's data is lifted verbatim, " <>
          "adding equation_id:, spec_id:, bundle_id:, family_id:, verification_status:, policy_posterior:, f:, g:, best_policy_index: " <>
          "(a :supervised / :attached run sends only the three keys)"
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
      payload:
        "%{action: atom, t: int, agent_id: String.t(), equation_id: String.t(), spec_id: String.t(), bundle_id: String.t(), " <>
          "family_id: String.t(), verification_status: atom, policy_posterior: [float], f: [float], g: [float], best_policy_index: int}"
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
