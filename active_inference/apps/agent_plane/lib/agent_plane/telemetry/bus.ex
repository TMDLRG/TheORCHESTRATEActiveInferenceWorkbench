defmodule AgentPlane.Telemetry.Bus do
  @moduledoc """
  Plan §8.6 — forwards JIDO's built-in telemetry onto `WorldModels.Bus`.

  Attaches at `AgentPlane.Application.start/2`. For every JIDO signal,
  directive, and cmd lifecycle event, emits a corresponding
  `runtime.*` event on the shared bus (and persists it via EventLog).

  This is what gives the Glass Engine insight into the supervised runtime
  layer without any Episode-level instrumentation.
  """

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.EquationMap
  alias AgentPlane.Telemetry.Context
  alias WorldModels.{Bus, Event, EventLog}

  @handler_id __MODULE__
  @scope_key :wm_telemetry_scope
  @dt_call_stop [:active_inference_core, :discrete_time, :call, :stop]

  @events [
    [:jido, :agent_server, :signal, :start],
    [:jido, :agent_server, :signal, :stop],
    [:jido, :agent_server, :signal, :exception],
    [:jido, :agent_server, :directive, :start],
    [:jido, :agent_server, :directive, :stop],
    [:jido, :agent_server, :directive, :exception],
    [:jido, :agent, :cmd, :start],
    [:jido, :agent, :cmd, :stop],
    [:jido, :agent, :cmd, :exception],
    # Plan §8.4 — per-equation spans from DiscreteTime.
    @dt_call_stop
  ]

  @spec attach() :: :ok | {:error, :already_exists}
  def attach do
    :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle/4, %{})
  end

  @spec detach() :: :ok
  def detach, do: :telemetry.detach(@handler_id)

  @doc false
  # Plan §8.4 -- DiscreteTime span. Issues #99 / #29-9: one Mnesia row per span
  # is O(#policies) per planning tick, so by default spans are *aggregated* per
  # `{fn, arity}` within the enclosing `Context.with_agent_context/2` scope and
  # flushed as one `equation.evaluated` event per equation when the scope ends
  # (`flush_scope/2`). Provenance is kept: every event carries the equation id
  # (#24) and the span count/total duration in its data.
  #
  # Configure with `config :agent_plane, :equation_telemetry, mode: ..., ...`:
  #
  #   * `mode: :aggregate` (default) -- described above. Spans outside any
  #     agent-context scope have no provenance and are dropped.
  #   * `mode: :full` -- emit every span as before (debug), capped at
  #     `:max_full_spans_per_scope` (default 1000) individual events per scope;
  #     the remainder is aggregated.
  #   * `mode: :off` -- no equation events.
  def handle(@dt_call_stop, measurements, metadata, _config) do
    if Bus.running?() do
      record_span(Context.current(), measurements, metadata)
    end

    :ok
  end

  # Default handler: every JIDO built-in event becomes a runtime.* event.
  def handle(event_name, measurements, metadata, _config) do
    unless Bus.running?() do
      :ok
    else
      type =
        "runtime." <>
          (event_name |> Enum.map_join(".", &Atom.to_string/1))

      event =
        Event.new(%{
          type: type,
          provenance: %{
            agent_id: Map.get(metadata, :agent_id),
            trace_id: Map.get(metadata, :jido_trace_id),
            span_id: Map.get(metadata, :jido_span_id)
          },
          data: %{
            measurements: measurements,
            metadata: safe_meta(metadata)
          }
        })

      safe_append(event)
    end
  end

  defp record_span(ctx, measurements, metadata) do
    cfg = Application.get_env(:agent_plane, :equation_telemetry, [])
    mode = Keyword.get(cfg, :mode, :aggregate)
    duration = Map.get(measurements, :duration, 0)
    # Issue #29 item 11: bundle provenance carried by the call outranks the ambient context.
    # Inner spans (no bundle argument) inherit it from the enclosing call.
    prov = Map.get(metadata, :provenance) || Process.get(:wm_dt_provenance)
    key = {Map.get(metadata, :fn), Map.get(metadata, :arity), prov}
    ctx = if ctx && prov, do: merge_provenance(ctx, prov), else: ctx

    case {mode, ctx} do
      {:off, _} ->
        :ok

      {:full, nil} ->
        emit_equation(
          %{},
          key,
          %{count: 1, duration_native: duration, max_native: duration},
          false
        )

      {:full, ctx} ->
        cap = Keyword.get(cfg, :max_full_spans_per_scope, 1000)
        scope = scope()

        if scope.full < cap do
          put_scope(%{scope | full: scope.full + 1})

          emit_equation(
            ctx,
            key,
            %{count: 1, duration_native: duration, max_native: duration},
            false
          )
        else
          aggregate(scope, key, duration)
        end

      {:aggregate, nil} ->
        :ok

      {:aggregate, _ctx} ->
        aggregate(scope(), key, duration)
    end
  end

  defp aggregate(scope, key, duration) do
    eq =
      Map.update(scope.eq, key, %{count: 1, duration_native: duration, max_native: duration}, fn
        %{count: c, duration_native: d, max_native: m} ->
          %{count: c + 1, duration_native: d + duration, max_native: max(m, duration)}
      end)

    put_scope(%{scope | eq: eq})
  end

  defp scope, do: Process.get(@scope_key) || %{full: 0, eq: %{}}
  defp put_scope(scope), do: Process.put(@scope_key, scope)

  @doc """
  Reset the per-scope span accumulator and return the previous one. Called by
  `AgentPlane.Telemetry.Context.with_agent_context/2` on scope entry.
  """
  @spec enter_scope() :: map() | nil
  def enter_scope do
    previous = Process.get(@scope_key)
    Process.delete(@scope_key)
    previous
  end

  @doc """
  Emit the aggregated `equation.evaluated` events accumulated since
  `enter_scope/0` under `ctx`'s provenance, then restore the `previous` scope.
  """
  @spec flush_scope(map(), map() | nil) :: :ok
  def flush_scope(ctx, previous) do
    scope = scope()
    if previous, do: put_scope(previous), else: Process.delete(@scope_key)

    if Bus.running?() do
      scope.eq
      |> Enum.sort()
      |> Enum.each(fn {key, agg} -> emit_equation(ctx, key, agg, true) end)
    end

    :ok
  end

  # The call's own bundle/spec/family override the ambient context. If the ambient
  # context belongs to a DIFFERENT bundle it is not this call's agent: drop the
  # agent id rather than mis-tag the span (issue #29 item 11).
  defp merge_provenance(ctx, prov) do
    foreign? =
      is_binary(Map.get(ctx, :bundle_id)) and is_binary(Map.get(prov, :bundle_id)) and
        ctx.bundle_id != prov.bundle_id

    ctx = if foreign?, do: Map.drop(ctx, [:agent_id, :world_run_id]), else: ctx
    Map.merge(ctx, prov)
  end

  defp emit_equation(ctx, {fn_name, arity, prov}, agg, aggregated?) do
    ctx = if prov, do: merge_provenance(ctx, prov), else: ctx
    equation_id = EquationMap.lookup(DiscreteTime, fn_name, arity)

    event =
      Event.new(%{
        type: "equation.evaluated",
        provenance: %{
          agent_id: Map.get(ctx, :agent_id),
          spec_id: Map.get(ctx, :spec_id),
          bundle_id: Map.get(ctx, :bundle_id),
          family_id: Map.get(ctx, :family_id),
          world_run_id: Map.get(ctx, :world_run_id),
          equation_id: equation_id,
          verification_status: Map.get(ctx, :verification_status)
        },
        data: %{
          module: "ActiveInferenceCore.DiscreteTime",
          fn_name: fn_name,
          arity: arity,
          count: agg.count,
          aggregated: aggregated?,
          duration_native: agg.duration_native,
          duration_us: System.convert_time_unit(agg.duration_native, :native, :microsecond),
          max_duration_us: System.convert_time_unit(agg.max_native, :native, :microsecond)
        }
      })

    safe_append(event)
  end

  defp safe_append(event) do
    try do
      :ok = EventLog.append(event)
    rescue
      # If the event-log table isn't up yet (e.g., during boot race),
      # drop the event rather than take down the caller.
      _ -> :ok
    end
  end

  # Keep only fields that are safe to serialize / meaningful to the UI.
  defp safe_meta(meta) do
    Map.take(meta, [
      :agent_id,
      :agent_module,
      :signal_type,
      :jido_instance,
      :action,
      :directive_types,
      :jido_trace_id,
      :jido_span_id,
      :jido_parent_span_id,
      :jido_causation_id,
      :duration,
      :directive_count
    ])
  end
end
