defmodule AgentPlane.RegionObsAdapter do
  @moduledoc """
  Observation adapter of the two-level example agent (L5): the maze observation without
  its cue and start bits, plus the region the world reports.

  One categorical with `64 * R` outcomes, `R` the number of regions of the maze:

      base   = wall_sig * 4 + goal * 2 + hit        (0..63, as `AgentPlane.ObsAdapter`)
      o      = base * R + region                    (0..64R-1)

  This module is the only place the index is defined;
  `AgentPlane.BundleBuilder.TwoLevel` fills A and C through it.

  The width depends on the maze, so this adapter cannot answer `n_obs/0` or encode a
  packet on its own: `to_obs_vector/2` and `n_obs/1` take the bundle
  (`AgentPlane.Actions.Perceive` and `AgentPlane.BundleValidator` call these when an
  adapter exports them).

  A packet without the `:region` channel is an error, never region 0: the blanket of a
  two-level agent must carry the channel (`SharedContracts.Blanket.with_region_channel/2`).
  """

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.ObsAdapter
  alias SharedContracts.ObservationPacket

  @n_base 64

  @doc "Number of wall-signature / goal / hit codes (64)."
  @spec n_base() :: pos_integer()
  def n_base, do: @n_base

  @doc "Width of the observation vector of a two-level `bundle`: `64 * R`."
  @spec n_obs(map()) :: pos_integer()
  def n_obs(%{two_level: %{n_regions: n_regions}}), do: @n_base * n_regions

  @doc "The outcome index of a base code and a region, for a maze with `n_regions` regions."
  @spec obs_index(0..63, non_neg_integer(), pos_integer()) :: non_neg_integer()
  def obs_index(base, region, n_regions)
      when is_integer(base) and base >= 0 and base < @n_base and is_integer(region) and
             region >= 0 and
             region < n_regions,
      do: base * n_regions + region

  @doc "Inverse of `obs_index/3`: `{base, region}`."
  @spec decode_index(non_neg_integer(), pos_integer()) :: {0..63, non_neg_integer()}
  def decode_index(o, n_regions) when is_integer(o) and o >= 0 and o < @n_base * n_regions,
    do: {div(o, n_regions), rem(o, n_regions)}

  @doc """
  The base code (0..63) of a maze observation packet: `AgentPlane.ObsAdapter`'s index
  without its cue and start bits.
  """
  @spec base_index(ObservationPacket.t()) :: 0..63
  def base_index(%ObservationPacket{} = packet) do
    flat = packet |> ObsAdapter.to_obs_vector() |> Enum.find_index(&(&1 == 1.0))
    div(flat, div(ObsAdapter.n_obs(), @n_base))
  end

  @doc """
  Project an observation packet to the one-hot observation vector of the two-level
  `bundle`. Raises `ArgumentError` when the packet has no `:region` channel or names a
  region the bundle does not have.
  """
  @spec to_obs_vector(ObservationPacket.t(), map()) :: [float()]
  def to_obs_vector(%ObservationPacket{channels: channels} = packet, %{
        two_level: %{n_regions: n_regions}
      }) do
    region =
      case Map.fetch(channels, :region) do
        {:ok, region} when is_integer(region) and region >= 0 and region < n_regions ->
          region

        {:ok, other} ->
          raise ArgumentError,
                "RegionObsAdapter: region #{inspect(other)} is not one of the model's " <>
                  "#{n_regions} regions (0..#{n_regions - 1})"

        :error ->
          raise ArgumentError,
                "RegionObsAdapter: the observation has no :region channel " <>
                  "(got #{inspect(Map.keys(channels))}); a two-level agent must be started " <>
                  "with a blanket that carries it"
      end

    M.one_hot(@n_base * n_regions, obs_index(base_index(packet), region, n_regions))
  end
end
