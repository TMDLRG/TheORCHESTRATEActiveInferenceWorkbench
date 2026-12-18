defmodule SharedContracts.ObservationPacket do
  @moduledoc """
  The only payload the world is allowed to send to the agent.

  Every channel exposed here is explicitly configured by the user in the
  workbench UI via `SharedContracts.Blanket`. The world MUST NOT write any
  fields except those listed in the blanket's `observation_channels`.

  ## Fields

    * `:t` — the integer time-step this packet describes. Monotonic per run.
    * `:channels` — map from channel name (atom) to its value. Every channel
      here must also appear in the blanket spec.
    * `:world_run_id` — run-scoped identifier (never the world's internal
      state). The agent may use this for telemetry only.
    * `:terminal?` — `true` iff the world has reached a terminal condition.
      This is the *single* exception to "observation channels only" — it is
      needed so the runtime can stop the agent cleanly without re-reading
      world state.

  No raw map coordinates, grid handles, or goal coordinates are transmitted
  unless the user explicitly opted the corresponding channel into the blanket.

  ## Completeness: a world sends every channel its blanket declares

  `new/1` checks the channels a packet carries (declared names, values in the
  channel's alphabet); it does **not** require every declared channel. A packet
  with a subset is valid here: the contract tests and many fixtures build one, and
  what an absent channel means depends on the agent's model, so the agent-side
  adapter decides (issue #142):

    * `AgentPlane.BirdsongObsAdapter` and `AgentPlane.MeadowObsAdapter` raise on a
      missing (or string-keyed) channel: they have no reading for it.
    * `AgentPlane.ObsAdapter` (mazes) reads an absent channel as "nothing there"
      (an open wall, no wall hit, an unknown goal cue, not the start tile), the
      same reading it gives a channel the blanket leaves out (issue #321).

  So a world must emit every channel its blanket declares, or a maze agent reads
  the gaps as observations. Every shipped encoder does (`WorldPlane.ObservationEncoder`,
  the bird meadow's and the birdsong world's packets;
  `world_plane/test/regressions/issue_142_packet_completeness_test.exs`).
  """

  @enforce_keys [:t, :channels, :world_run_id, :terminal?]
  defstruct [:t, :channels, :world_run_id, :terminal?]

  @type channel_name :: atom()
  @type channel_value :: term()

  @type t :: %__MODULE__{
          t: non_neg_integer(),
          channels: %{channel_name() => channel_value()},
          world_run_id: String.t(),
          terminal?: boolean()
        }

  @doc """
  Construct an observation packet, verifying that every channel it carries
  is allowed by the blanket and carries a value from that channel's
  `channel_specs` alphabet, that `t >= 0` and that `terminal?` is a boolean.
  Raises `ArgumentError` otherwise. A packet may carry a subset of the blanket's
  channels; see "Completeness" in the moduledoc for who must send them all.
  """
  @spec new(%{
          t: non_neg_integer(),
          channels: %{atom() => term()},
          world_run_id: String.t(),
          terminal?: boolean(),
          blanket: SharedContracts.Blanket.t()
        }) :: t()
  def new(%{t: t, channels: channels, world_run_id: id, terminal?: term, blanket: blanket}) do
    # Issue #33: validate the whole packet, not just the channel names.
    unless is_integer(t) and t >= 0 do
      raise ArgumentError, "t must be a non-negative integer, got #{inspect(t)}"
    end

    unless is_boolean(term) do
      raise ArgumentError, "terminal? must be a boolean, got #{inspect(term)}"
    end

    unless is_map(channels) do
      raise ArgumentError, "channels must be a map, got #{inspect(channels)}"
    end

    allowed = MapSet.new(blanket.observation_channels)

    Enum.each(Map.keys(channels), fn ch ->
      unless MapSet.member?(allowed, ch) do
        raise ArgumentError,
              "blanket violation: observation channel #{inspect(ch)} is not exposed by the blanket"
      end
    end)

    Enum.each(channels, fn {ch, value} ->
      unless value_allowed?(Map.get(blanket.channel_specs || %{}, ch), value) do
        raise ArgumentError,
              "blanket violation: #{inspect(value)} is not a value of observation channel #{inspect(ch)}"
      end
    end)

    %__MODULE__{t: t, channels: channels, world_run_id: id, terminal?: term}
  end

  # A channel without a spec is unconstrained (the blanket says nothing about
  # its values); a spec is enforced.
  defp value_allowed?(nil, _value), do: true
  defp value_allowed?(%{values: values}, value) when is_list(values), do: value in values

  defp value_allowed?(%{values: {:int, n}}, value),
    do: is_integer(value) and value >= 0 and value < n

  defp value_allowed?(%{kind: :bool}, value), do: is_boolean(value)
  defp value_allowed?(%{kind: :scalar}, value), do: is_number(value)
  defp value_allowed?(_spec, _value), do: true
end
