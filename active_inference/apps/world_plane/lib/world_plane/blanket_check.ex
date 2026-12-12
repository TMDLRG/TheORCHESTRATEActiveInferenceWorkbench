defmodule WorldPlane.BlanketCheck do
  @moduledoc """
  The one validator for what a maze world will boot with (issue #289), shared by
  `WorldPlane.Engine.init/1` and `WorldPlane.WorldRegistry.boot/2` so a malformed
  blanket or run id is a boot error, never a crash on the first step.
  """

  alias SharedContracts.Blanket
  alias WorldPlane.ObservationEncoder

  @moves [:move_north, :move_south, :move_east, :move_west]

  @doc "`:ok` or `{:error, reason}` for a run id and blanket."
  @spec validate(term(), term()) :: :ok | {:error, term()}
  def validate(run_id, blanket) do
    with :ok <- run_id(run_id), do: blanket(blanket)
  end

  @doc "`:ok` for a non-empty binary run id."
  @spec run_id(term()) :: :ok | {:error, {:invalid_run_id, term()}}
  def run_id(id) when is_binary(id) and id != "", do: :ok
  def run_id(id), do: {:error, {:invalid_run_id, id}}

  @doc """
  `:ok` for a `Blanket` whose observation channels are a non-empty list of channels
  the maze encoder can produce, whose action vocabulary is a non-empty list of maze
  moves, and whose `channel_specs` is a map.
  """
  @spec blanket(term()) :: :ok | {:error, term()}
  def blanket(%Blanket{
        observation_channels: chans,
        action_vocabulary: actions,
        channel_specs: specs
      }) do
    cond do
      not (is_list(chans) and chans != []) ->
        {:error, {:invalid_blanket, :observation_channels}}

      not (is_list(actions) and actions != []) ->
        {:error, {:invalid_blanket, :action_vocabulary}}

      not is_map(specs) ->
        {:error, {:invalid_blanket, :channel_specs}}

      (bad = Enum.reject(chans, &(&1 in ObservationEncoder.supported_channels()))) != [] ->
        {:error, {:unsupported_channels, bad}}

      (bad = Enum.reject(actions, &(&1 in @moves))) != [] ->
        {:error, {:unsupported_actions, bad}}

      true ->
        :ok
    end
  end

  def blanket(other), do: {:error, {:invalid_blanket, other}}
end
