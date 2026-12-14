defmodule WorkbenchWeb.GlassLive.History do
  @moduledoc """
  What the per-agent Glass page keeps about an agent's event log (issue #70).

  The page used to hold every event and re-read, re-sort and re-fold the whole
  log on each new one. It now holds this bounded summary: counts by type and by
  equation, the time range, the folded state, one sample action event for the
  provenance trace, and the newest `recent_max/0` events. `add/2` updates it from
  the bus; `load/1` builds it once from the log.
  """

  alias WorldModels.{Event, EventLog}

  @recent_max 500
  @page 100

  defstruct count: 0,
            by_type: %{},
            by_equation: %{},
            first_ts: nil,
            last_ts: nil,
            last_spec_id: nil,
            first_action: nil,
            state: %{},
            recent: []

  @type t :: %__MODULE__{}

  @doc "How many of the newest events are kept in memory."
  @spec recent_max() :: pos_integer()
  def recent_max, do: @recent_max

  @doc """
  Build the summary from the log. Runs in a short-lived process so the full
  history never sits on the caller's heap.
  """
  @spec load(String.t()) :: t()
  def load(agent_id) do
    isolated(fn -> add(%__MODULE__{}, EventLog.query(agent_id: agent_id, order: :asc)) end)
  end

  @doc "Add events (oldest first). Events already among the recent ones are skipped."
  @spec add(t(), [Event.t()]) :: t()
  def add(%__MODULE__{} = h, events) do
    known = MapSet.new(h.recent, & &1.id)
    new = Enum.reject(events, &MapSet.member?(known, &1.id))
    h = Enum.reduce(new, h, &count/2)
    %{h | recent: Enum.take(Enum.reverse(new) ++ h.recent, @recent_max)}
  end

  defp count(%Event{} = e, h) do
    equation = Map.get(e.provenance, :equation_id)

    %{
      h
      | count: h.count + 1,
        by_type: Map.update(h.by_type, e.type, 1, &(&1 + 1)),
        by_equation:
          if(equation, do: Map.update(h.by_equation, equation, 1, &(&1 + 1)), else: h.by_equation),
        first_ts: h.first_ts || e.ts_usec,
        last_ts: max(h.last_ts || e.ts_usec, e.ts_usec),
        last_spec_id: Map.get(e.provenance, :spec_id) || h.last_spec_id,
        first_action: h.first_action || if(e.type == "agent.action_emitted", do: e),
        state: EventLog.fold_state(e, h.state)
    }
  end

  @doc """
  The newest events matching the filters, newest first. Served from memory when
  the recent events cover it; otherwise the log is searched.
  """
  @spec river(t(), String.t(), String.t() | nil, String.t() | nil) :: [Event.t()]
  def river(%__MODULE__{} = h, agent_id, type, equation) do
    hits = h.recent |> Enum.filter(&matches?(&1, type, equation)) |> Enum.take(@page)

    if length(hits) == @page or h.count <= length(h.recent) do
      hits
    else
      # Bounded, indexed query: a rare equation costs its matches, not the agent's
      # whole history (issue #336).
      isolated(fn ->
        [agent_id: agent_id, order: :desc, type: type, equation_id: equation, limit: @page]
        |> Enum.reject(fn {_k, v} -> is_nil(v) end)
        |> EventLog.query()
      end)
    end
  end

  @doc "Merge newly arrived events into an already filtered river."
  @spec extend_river([Event.t()], [Event.t()], String.t() | nil, String.t() | nil) :: [Event.t()]
  def extend_river(river, events, type, equation) do
    known = MapSet.new(river, & &1.id)

    events
    |> Enum.filter(&(matches?(&1, type, equation) and not MapSet.member?(known, &1.id)))
    |> Enum.reverse()
    |> Kernel.++(river)
    |> Enum.take(@page)
  end

  defp matches?(e, type, equation) do
    (is_nil(type) or e.type == type) and
      (is_nil(equation) or Map.get(e.provenance, :equation_id) == equation)
  end

  @doc "The state as of `ts_usec` and how many events led to it."
  @spec at(String.t(), integer()) :: %{state: map(), count: non_neg_integer()}
  def at(agent_id, ts_usec) do
    isolated(fn ->
      %{events: events, state: state} = EventLog.snapshot_at(agent_id, ts_usec)
      %{state: state, count: length(events)}
    end)
  end

  defp isolated(fun), do: fun |> Task.async() |> Task.await(30_000)
end
