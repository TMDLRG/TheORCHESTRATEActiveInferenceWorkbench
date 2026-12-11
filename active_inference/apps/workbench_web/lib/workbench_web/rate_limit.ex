defmodule WorkbenchWeb.RateLimit do
  @moduledoc """
  Per-owner rate limit plus a global concurrency cap for the endpoints that
  call the local model / TTS server (issues #93, #163).

  `acquire/3` returns `{:ok, ref}` when the caller may proceed (the slot is
  freed by `release/1`, or automatically if the caller process dies) and
  `{:error, {:rate_limited | :busy, retry_after_seconds}}` otherwise.
  """
  use GenServer

  @window_ms 60_000

  @doc "Start the limiter (named `#{inspect(__MODULE__)}`)."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Try to take a slot in `bucket` for `owner`.

  Options: `:per_minute` (requests per owner per minute) and `:max_concurrent`
  (in-flight requests across all owners). Fails closed with `{:error,
  {:busy, 1}}` if the limiter is not running.
  """
  @spec acquire(atom(), String.t(), keyword()) ::
          {:ok, reference()} | {:error, {:rate_limited | :busy, pos_integer()}}
  def acquire(bucket, owner, opts) do
    GenServer.call(__MODULE__, {:acquire, bucket, owner, self(), opts}, 1_000)
  catch
    :exit, _ -> {:error, {:busy, 1}}
  end

  @doc "Free a slot taken by `acquire/3`."
  @spec release(reference()) :: :ok
  def release(ref), do: GenServer.cast(__MODULE__, {:release, ref})

  @impl true
  def init(_opts), do: {:ok, %{hits: %{}, inflight: %{}}}

  @impl true
  def handle_call({:acquire, bucket, owner, pid, opts}, _from, state) do
    now = System.monotonic_time(:millisecond)
    per_minute = Keyword.get(opts, :per_minute, 10)
    max_concurrent = Keyword.get(opts, :max_concurrent, 2)

    key = {bucket, owner}
    recent = state.hits |> Map.get(key, []) |> Enum.filter(&(&1 > now - @window_ms))
    running = Enum.count(state.inflight, fn {_ref, {b, _mon}} -> b == bucket end)

    cond do
      length(recent) >= per_minute ->
        retry = max(div(List.last(recent) + @window_ms - now, 1000), 1)
        {:reply, {:error, {:rate_limited, retry}}, put_in(state.hits[key], recent)}

      running >= max_concurrent ->
        {:reply, {:error, {:busy, 2}}, put_in(state.hits[key], recent)}

      true ->
        mon = Process.monitor(pid)
        ref = make_ref()

        state =
          state
          |> put_in([:hits, key], [now | recent])
          |> put_in([:inflight, ref], {bucket, mon})

        {:reply, {:ok, ref}, prune(state, now)}
    end
  end

  @impl true
  def handle_cast({:release, ref}, state), do: {:noreply, drop(state, ref)}

  @impl true
  def handle_info({:DOWN, mon, :process, _pid, _reason}, state) do
    case Enum.find(state.inflight, fn {_ref, {_b, m}} -> m == mon end) do
      {ref, _} -> {:noreply, drop(state, ref)}
      nil -> {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp drop(state, ref) do
    case Map.pop(state.inflight, ref) do
      {{_b, mon}, rest} ->
        Process.demonitor(mon, [:flush])
        %{state | inflight: rest}

      {nil, _} ->
        state
    end
  end

  # Keep the hit table from growing without bound.
  defp prune(%{hits: hits} = state, now) when map_size(hits) > 5_000 do
    kept =
      for {k, ts} <- hits,
          fresh = Enum.filter(ts, &(&1 > now - @window_ms)),
          fresh != [],
          into: %{} do
        {k, fresh}
      end

    %{state | hits: kept}
  end

  defp prune(state, _now), do: state
end
