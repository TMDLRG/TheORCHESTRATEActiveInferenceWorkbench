defmodule WorkbenchWeb.RunOwners do
  @moduledoc """
  Maps an Episode `session_id` to the browser `owner_id` that created it
  (issue #43). Only the owner may mount `/studio/run/:id` or stop / reset /
  archive / trash it, and only the owner sees it in the "Running" chip.

  Runs with no recorded owner are treated as owned by nobody (deny by default).
  Entries for runs that no longer exist are pruned on every `claim/2`.
  """
  use GenServer

  @table __MODULE__
  @registry WorkbenchWeb.Episode.Registry

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @doc "Record `owner_id` as the owner of `session_id`."
  @spec claim(String.t(), String.t() | nil) :: :ok
  def claim(session_id, owner_id) when is_binary(session_id) and is_binary(owner_id) do
    prune()
    true = :ets.insert(@table, {session_id, owner_id})
    :ok
  end

  def claim(_session_id, _owner_id), do: :ok

  @doc "True only when `owner_id` is the recorded owner of `session_id`."
  @spec owner?(String.t(), String.t() | nil) :: boolean()
  def owner?(session_id, owner_id) when is_binary(session_id) and is_binary(owner_id) do
    case :ets.lookup(@table, session_id) do
      [{^session_id, ^owner_id}] -> true
      _ -> false
    end
  end

  def owner?(_session_id, _owner_id), do: false

  defp prune do
    for {sid, _} <- :ets.tab2list(@table), Registry.lookup(@registry, sid) == [] do
      :ets.delete(@table, sid)
    end

    :ok
  end

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    {:ok, %{}}
  end
end
