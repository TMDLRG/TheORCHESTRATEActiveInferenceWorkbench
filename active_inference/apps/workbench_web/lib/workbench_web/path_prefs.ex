defmodule WorkbenchWeb.PathPrefs do
  @moduledoc """
  Per-browser learning-path preference (issue #110).

  The `suite_path` cookie reaches LiveViews only through the session captured
  when the websocket connected, so a path picked in the hub was invisible to a
  chapter/session opened by live navigation until a full reload. The picker
  also records the choice here, keyed by the signed `owner_id`; mounts prefer
  it over the stale session value. The ETS table is owned by
  `WorkbenchWeb.RunOwners`; a missing table just means "no preference".
  """

  @table __MODULE__
  @valid ~w(kid real equation derivation)

  @doc "Create the ETS table (called by the owning process)."
  @spec init_table() :: :ok
  def init_table do
    :ets.new(@table, [:named_table, :public, read_concurrency: true])
    :ok
  end

  @doc "Remember `path` for `owner_id` (ignored for unknown paths/owners)."
  @spec put(String.t() | nil, term()) :: :ok
  def put(owner_id, path) when is_binary(owner_id) and path in @valid do
    :ets.insert(@table, {owner_id, path})
    :ok
  rescue
    ArgumentError -> :ok
  end

  def put(_owner_id, _path), do: :ok

  @doc "The effective path: the owner's recorded choice, else `fallback` (normalised)."
  @spec resolve(String.t() | nil, term()) :: String.t()
  def resolve(owner_id, fallback) do
    case owner_id && lookup(owner_id) do
      path when is_binary(path) -> path
      _ -> normalise(fallback)
    end
  end

  defp lookup(owner_id) do
    case :ets.lookup(@table, owner_id) do
      [{_, path}] -> path
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp normalise(v) when is_atom(v) and not is_nil(v), do: normalise(Atom.to_string(v))
  defp normalise(v) when is_binary(v) and v in @valid, do: v
  defp normalise(_), do: "real"
end
