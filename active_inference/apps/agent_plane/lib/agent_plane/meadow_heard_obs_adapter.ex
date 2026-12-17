defmodule AgentPlane.MeadowHeardObsAdapter do
  @moduledoc """
  Observation adapter for the ConvergentBird: only what the bird hears.

  One categorical with 49 outcomes: silence, or one (amplitude, token, bearing)
  of `{soft, medium, loud} x {t1..t4} x {north, east, south, west}`.

  The meadow's `wall_sig` and `self_sang_token` channels are not read. In this
  bird's model neither depends on the hidden state and C prefers neither, so
  keeping them would add the same constant to every policy's F and G.
  """

  alias ActiveInferenceCore.Math, as: M
  alias SharedContracts.{Blanket, ObservationPacket}

  @outcomes [{:silence, :none, :none}] ++
              for(
                amp <- [:soft, :medium, :loud],
                token <- Blanket.meadow_song_tokens(),
                bearing <- [:north, :east, :south, :west],
                do: {amp, token, bearing}
              )

  @index @outcomes |> Enum.with_index() |> Map.new()
  @n_obs length(@outcomes)
  @channels [:hearing_amp, :hearing_token, :hearing_bearing]

  @typedoc "What was heard: amplitude, token and bearing."
  @type outcome :: {atom(), atom(), atom()}

  @doc "Number of outcomes: the width of the observation vector."
  @spec n_obs() :: pos_integer()
  def n_obs, do: @n_obs

  @doc "All outcomes, in index order."
  @spec outcomes() :: [outcome()]
  def outcomes, do: @outcomes

  @doc "Index of a heard triple. Raises on a triple the blanket cannot produce."
  @spec obs_index(atom(), atom(), atom()) :: non_neg_integer()
  def obs_index(amp, token, bearing) do
    case Map.fetch(@index, {amp, token, bearing}) do
      {:ok, i} ->
        i

      :error ->
        raise ArgumentError,
              "MeadowHeardObsAdapter: unsupported heard triple " <>
                inspect({amp, token, bearing})
    end
  end

  @doc "Inverse of `obs_index/3`."
  @spec decode_index(non_neg_integer()) :: outcome()
  def decode_index(i) when i in 0..(@n_obs - 1)//1, do: Enum.at(@outcomes, i)

  @doc "Project an `ObservationPacket` to its one-hot obs vector."
  @spec to_obs_vector(ObservationPacket.t()) :: [float()]
  def to_obs_vector(%ObservationPacket{channels: channels}) do
    missing = Enum.reject(@channels, &Map.has_key?(channels, &1))

    unless missing == [] do
      raise ArgumentError,
            "MeadowHeardObsAdapter: missing observation channel(s) #{inspect(missing)}"
    end

    M.one_hot(
      @n_obs,
      obs_index(channels.hearing_amp, channels.hearing_token, channels.hearing_bearing)
    )
  end
end
