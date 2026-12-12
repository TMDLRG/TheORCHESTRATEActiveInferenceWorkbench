defmodule AgentPlane.ObsAdapter do
  @moduledoc """
  Adapter that maps a `SharedContracts.ObservationPacket` onto the
  agent's categorical observation vector.

  The observation space combines five factors into one 640-way one-hot:

    * wall signature — a 4-bit code (N/E/S/W) of which sides of the current tile
      are walls.
    * goal_here — 1 when the agent is on the goal tile (`goal_cue == :here` or
      `tile == :goal`).
    * wall_hit — 1 when the last action was blocked by a wall.
    * cue direction — the goal bearing `:north | :south | :east | :west`, or
      `:unknown` (on the goal, at a local minimum, or when the channel is not in
      the blanket). Issue #52: this used to be discarded.
    * start — 1 when the `tile` channel says `:start`. Also used to be discarded.

      base    = wall_sig * 4 + goal * 2 + hit          (0..63, the old index)
      obs_idx = base * 10 + cue * 2 + start            (0..639)

  A channel the blanket omits is reported at its canonical value (cue
  `:unknown`, start 0, hit 0, wall bit 0); `AgentPlane.BundleBuilder.for_maze/1`
  builds A so those observations carry the probability of the whole class.

  The encoder lives here so the core math stays source-faithful and
  independent of channel choice.
  """

  alias ActiveInferenceCore.Math, as: M
  alias SharedContracts.ObservationPacket

  @cue_slots [:north, :south, :east, :west, :unknown]
  @n_cue length(@cue_slots)
  @n_base 64
  @n_obs @n_base * @n_cue * 2

  @spec n_obs() :: non_neg_integer()
  def n_obs, do: @n_obs

  @doc "Derive the categorical observation vector from an observation packet."
  @spec to_obs_vector(ObservationPacket.t()) :: [float()]
  def to_obs_vector(%ObservationPacket{channels: channels}) do
    M.one_hot(@n_obs, combined_index(channels))
  end

  @doc """
  Pure-data helper — returns the combined-obs index for a (wall_sig,
  goal, hit) triple. Useful for `AgentPlane.BundleBuilder` to fill A
  without duplicating the encoding scheme.
  """
  @spec obs_index(0..15, boolean(), boolean()) :: 0..639
  def obs_index(wall_sig, goal?, hit?), do: obs_index(wall_sig, goal?, hit?, :unknown, false)

  @doc "Full index: `obs_index/3`'s base plus the goal-cue direction and the start-tile bit."
  @spec obs_index(0..15, boolean(), boolean(), atom(), boolean()) :: 0..639
  def obs_index(wall_sig, goal?, hit?, cue, start?)
      when wall_sig in 0..15 and is_boolean(goal?) and is_boolean(hit?) and is_boolean(start?) do
    cue_idx = Enum.find_index(@cue_slots, &(&1 == cue)) || @n_cue - 1
    base = wall_sig * 4 + if(goal?, do: 2, else: 0) + if(hit?, do: 1, else: 0)
    base * @n_cue * 2 + cue_idx * 2 + if(start?, do: 1, else: 0)
  end

  @doc "The goal-cue alphabet carried by the observation, in index order."
  @spec cue_slots() :: [atom()]
  def cue_slots, do: @cue_slots

  # -- Internals --------------------------------------------------------------

  defp combined_index(channels) do
    wall_sig =
      [
        {:wall_north, 0},
        {:wall_east, 1},
        {:wall_south, 2},
        {:wall_west, 3}
      ]
      |> Enum.reduce(0, fn {ch, bit}, acc ->
        case Map.get(channels, ch) do
          :wall -> Bitwise.bor(acc, Bitwise.bsl(1, bit))
          _ -> acc
        end
      end)

    goal_here? =
      Map.get(channels, :goal_cue) == :here or
        Map.get(channels, :tile) == :goal

    hit? = Map.get(channels, :wall_hit) == :hit
    cue = Map.get(channels, :goal_cue)
    cue = if cue in [:north, :south, :east, :west], do: cue, else: :unknown
    start? = Map.get(channels, :tile) == :start

    obs_index(wall_sig, goal_here?, hit?, cue, start?)
  end
end
