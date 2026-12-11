defmodule AgentPlane.CueTaskObsAdapter do
  @moduledoc """
  Observation adapter for the cue-task bundle (5 outcomes: neutral, cue_l,
  cue_r, reward, loss). Without it `Perceive` fell back to the 64-wide maze
  `ObsAdapter` and the cue observations were silently truncated away (issue
  #15).

  Accepts an `ObservationPacket` (or any map) whose `channels` carry either
  `outcome: atom` (one of the `CueTask.obs_index/1` atoms) or a ready
  `obs_vector` of length 5.
  """

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.BundleBuilder.CueTask

  @n_obs 5

  @doc "Width of the cue-task observation vector."
  @spec n_obs() :: pos_integer()
  def n_obs, do: @n_obs

  @doc "One-hot observation vector for a cue-task observation packet."
  @spec to_obs_vector(map()) :: [float()]
  def to_obs_vector(%{channels: %{outcome: outcome}}) when is_atom(outcome),
    do: M.one_hot(@n_obs, CueTask.obs_index(outcome))

  def to_obs_vector(%{channels: %{obs_vector: v}}) when is_list(v) and length(v) == @n_obs,
    do: v

  def to_obs_vector(other) do
    raise ArgumentError,
          "CueTaskObsAdapter expects channels with an :outcome atom or a length-#{@n_obs} " <>
            ":obs_vector, got #{inspect(other)}"
  end
end
