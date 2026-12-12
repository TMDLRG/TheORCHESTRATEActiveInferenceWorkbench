defmodule WorkbenchWeb.RateLimit do
  @moduledoc """
  Rate and concurrency limits for the endpoints that call the local model / TTS
  server (issues #93, #163, #230).

  An owner id is free: any visit without a cookie gets a new one. So next to the
  per-owner limit there is one per client address, and one client can never hold
  every slot.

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

  Options:

    * `:per_minute` -- requests per owner per minute;
    * `:max_concurrent` -- in-flight requests across all callers;
    * `:client` -- the caller's `WorkbenchWeb.ClientIp.key/1`, with
      `:client_per_minute` (default 4 x `:per_minute`) and `:client_concurrent`
      (default one less than `:max_concurrent`, at least 1).

  Fails closed with `{:error,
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
  def init(_opts) do
    :timer.send_interval(@window_ms, :prune)
    {:ok, %{hits: %{}, inflight: %{}}}
  end

  @impl true
  def handle_call({:acquire, bucket, owner, pid, opts}, _from, state) do
    now = System.monotonic_time(:millisecond)
    per_minute = Keyword.get(opts, :per_minute, 10)
    max_concurrent = Keyword.get(opts, :max_concurrent, 2)
    client = Keyword.get(opts, :client)

    # {key in `hits`, limit}; the client's comes second.
    limits =
      [{{bucket, :owner, owner}, per_minute}] ++
        if client,
          do: [
            {{bucket, :client, client}, Keyword.get(opts, :client_per_minute, 4 * per_minute)}
          ],
          else: []

    running = for {_ref, {^bucket, c, _mon}} <- state.inflight, do: c
    client_max = Keyword.get(opts, :client_concurrent, max(max_concurrent - 1, 1))

    over =
      Enum.find_value(limits, fn {key, limit} ->
        recent = recent(state, key, now)
        if length(recent) >= limit, do: List.last(recent)
      end)

    cond do
      over ->
        retry = max(div(over + @window_ms - now, 1000), 1)
        {:reply, {:error, {:rate_limited, retry}}, state}

      length(running) >= max_concurrent or
          (client != nil and Enum.count(running, &(&1 == client)) >= client_max) ->
        {:reply, {:error, {:busy, 2}}, state}

      true ->
        mon = Process.monitor(pid)
        ref = make_ref()

        hits =
          Enum.reduce(limits, state.hits, fn {key, _}, hits ->
            Map.put(hits, key, [now | recent(state, key, now)])
          end)

        {:reply, {:ok, ref},
         %{state | hits: hits, inflight: Map.put(state.inflight, ref, {bucket, client, mon})}}
    end
  end

  @impl true
  def handle_cast({:release, ref}, state), do: {:noreply, drop(state, ref)}

  @impl true
  def handle_info({:DOWN, mon, :process, _pid, _reason}, state) do
    case Enum.find(state.inflight, fn {_ref, {_b, _c, m}} -> m == mon end) do
      {ref, _} -> {:noreply, drop(state, ref)}
      nil -> {:noreply, state}
    end
  end

  # Keep the hit table from growing without bound.
  def handle_info(:prune, state) do
    now = System.monotonic_time(:millisecond)

    hits =
      for {key, _} <- state.hits, fresh = recent(state, key, now), fresh != [], into: %{} do
        {key, fresh}
      end

    {:noreply, %{state | hits: hits}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp recent(state, key, now),
    do: state.hits |> Map.get(key, []) |> Enum.filter(&(&1 > now - @window_ms))

  defp drop(state, ref) do
    case Map.pop(state.inflight, ref) do
      {{_b, _c, mon}, rest} ->
        Process.demonitor(mon, [:flush])
        %{state | inflight: rest}

      {nil, _} ->
        state
    end
  end
end
