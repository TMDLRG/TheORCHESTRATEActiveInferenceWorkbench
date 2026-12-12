defmodule WorldModels.EventLog.Janitor do
  @moduledoc """
  Plan §8.5 — periodic retention worker.

  Purges events older than `:retention_ms` (default 7 days) every
  `:interval_ms` (default 1 hour). Runs as a plain `GenServer`; tests can
  spin it up with tiny retention to verify behavior.

  A failed purge (Mnesia stopped, table loading, aborted transaction — issue
  #113) is logged and retried with exponential backoff (`:retry_backoff_ms`
  doubling up to `:interval_ms`); the worker never crashes on a storage error,
  so retention cannot silently stop and a supervisor cannot be pushed into
  restart intensity during Mnesia restarts.

  Options: `:retention_ms`, `:interval_ms`, `:retry_backoff_ms` (default
  5_000), `:name`, and `:notify` (a pid that receives
  `{:janitor_purge, :ok | {:error, reason}}` after every cycle).
  """

  use GenServer

  require Logger

  alias WorldModels.EventLog

  @default_retention_ms 7 * 24 * 60 * 60 * 1_000
  @default_interval_ms 60 * 60 * 1_000
  @default_backoff_ms 5_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    state = %{
      retention_ms: Keyword.get(opts, :retention_ms, @default_retention_ms),
      interval_ms: Keyword.get(opts, :interval_ms, @default_interval_ms),
      backoff_ms: Keyword.get(opts, :retry_backoff_ms, @default_backoff_ms),
      notify: Keyword.get(opts, :notify),
      failures: 0
    }

    schedule(state.interval_ms)
    {:ok, state}
  end

  @impl true
  def handle_info(:purge, state) do
    cutoff_usec = System.system_time(:microsecond) - state.retention_ms * 1_000
    result = safe_purge(cutoff_usec)

    if state.notify, do: send(state.notify, {:janitor_purge, result})

    case result do
      :ok ->
        schedule(state.interval_ms)
        {:noreply, %{state | failures: 0}}

      {:error, reason} ->
        failures = state.failures + 1

        Logger.warning(
          "EventLog retention purge failed (attempt #{failures}): #{inspect(reason)}; will retry"
        )

        schedule(min(state.interval_ms, state.backoff_ms * Integer.pow(2, min(failures, 10))))
        {:noreply, %{state | failures: failures}}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp safe_purge(cutoff_usec) do
    EventLog.purge_older_than(cutoff_usec)
  rescue
    e -> {:error, e}
  catch
    :exit, reason -> {:error, reason}
  end

  defp schedule(ms), do: Process.send_after(self(), :purge, ms)
end
