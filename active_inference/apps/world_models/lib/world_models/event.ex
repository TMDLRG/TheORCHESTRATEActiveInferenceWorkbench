defmodule WorldModels.Event do
  @moduledoc """
  Plan §8.2 — versioned event envelope for the unified WorldModels.Bus.

  Every artifact crossing the bus (signals, agent lifecycle, equation
  evaluations, world events) rides inside a `%Event{}` so every subscriber
  sees the same shape and the EventLog has a single canonical record.

  `:provenance` is the plan §7.1 tuple — foreign keys into the taxonomy and
  equation registry. Consumers resolve IDs against the registry at render
  time; we never snapshot book content into events.
  """

  @enforce_keys [:id, :ts, :ts_usec, :type, :provenance]
  defstruct [
    :id,
    :ts,
    :ts_usec,
    :version,
    :type,
    :provenance,
    :data
  ]

  @type provenance :: %{
          optional(:agent_id) => String.t() | nil,
          optional(:spec_id) => String.t() | nil,
          optional(:bundle_id) => String.t() | nil,
          optional(:family_id) => String.t() | nil,
          optional(:world_run_id) => String.t() | nil,
          optional(:equation_id) => String.t() | nil,
          optional(:trace_id) => String.t() | nil,
          optional(:span_id) => String.t() | nil
        }

  @type t :: %__MODULE__{
          id: String.t(),
          ts: DateTime.t(),
          ts_usec: integer(),
          version: String.t(),
          type: String.t(),
          provenance: provenance(),
          data: map()
        }

  @spec new(map() | keyword()) :: t()
  def new(opts) when is_list(opts), do: opts |> Map.new() |> new()

  def new(opts) when is_map(opts) do
    type = Map.fetch!(opts, :type)
    provenance = Map.fetch!(opts, :provenance)

    ts_usec =
      case Map.get(opts, :ts_usec) do
        nil -> System.system_time(:microsecond)
        n when is_integer(n) -> n
      end

    ts =
      case Map.get(opts, :ts) do
        nil -> DateTime.from_unix!(ts_usec, :microsecond)
        %DateTime{} = dt -> dt
      end

    %__MODULE__{
      id: Map.get_lazy(opts, :id, fn -> generate_id(ts_usec) end),
      ts: ts,
      ts_usec: ts_usec,
      version: Map.get(opts, :version, "1.0"),
      type: type,
      provenance: provenance,
      data: Map.get(opts, :data, %{})
    }
  end

  # Issue #122: the id embeds the event's `ts_usec` (base 36) so the log's
  # primary key `{ts_usec, id}` can be rebuilt from the id alone
  # (`ts_from_id/1`) and `EventLog.fetch_event/1` is a direct lookup instead of
  # a full-table scan. Ids passed explicitly (legacy/imported) carry no
  # timestamp and fall back to a scan.
  defp generate_id(ts_usec) do
    # Issue #84: a fixed-width monotonic sequence sits between the timestamp and
    # the random suffix, so events sharing a microsecond sort (the log key is
    # `{ts_usec, id}`) in creation order instead of by random id.
    seq =
      [:monotonic, :positive]
      |> :erlang.unique_integer()
      |> Integer.to_string(36)
      |> String.pad_leading(10, "0")

    "evt-" <>
      Integer.to_string(abs(ts_usec), 36) <>
      "-" <> seq <> "-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
  end

  @doc """
  Recover the `ts_usec` embedded in a generated event id, or `:error` for ids
  that do not carry one (legacy or caller-supplied ids).
  """
  @spec ts_from_id(String.t()) :: {:ok, integer()} | :error
  def ts_from_id(id) when is_binary(id) do
    with "evt-" <> rest <- id,
         [b36, _rand] <- String.split(rest, "-", parts: 2),
         {ts, ""} <- Integer.parse(b36, 36) do
      {:ok, ts}
    else
      _ -> :error
    end
  end
end
