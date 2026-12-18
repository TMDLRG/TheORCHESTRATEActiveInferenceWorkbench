defmodule WorkbenchWeb.SpeechController do
  @moduledoc """
  Reverse proxy for the ClaudeSpeak HTTP voice service (`http://127.0.0.1:7712`).
  The page only ever talks to this app: Phoenix adds the service's token to every
  upstream call, and the token never reaches the browser (#22, #46, #129).

  Narration of any length (a session, a whole chapter) goes through the service's job
  API one short segment at a time; `priv/static/assets/narration.js` cuts the text and
  plays the segments back to back:

    * `POST /speech/submit` `{text, voice?, rate?}` -> `{job_id, status, queued_behind,
      estimated_ms, voice}` (the service's `/voice/submit`),
    * `POST /speech/audio/:job_id` -> `202 {status, remaining_ms?}` while the job is
      queued or synthesizing (`remaining_ms` is the service's own estimate of the time
      left, which the page shows when a slow voice keeps it waiting), the `audio/wav`
      once it is done (`/voice/status`, `/voice/play`); `410` stopped, `404` unknown or
      expired, `502` synthesis failed,
    * `POST /speech/stop/:job_id` -> stops a job the page will not play any more
      (`/voice/stop`).

  Also:

    * `GET /speech/voices` -> list of voices (JSON; needs the session cookie), each with
      how fast it is on this machine: `realtime_factor` (null until measured),
      `expected_realtime_factor` and `slow` (cannot keep up with playback),
    * `POST /speech/speak` `{text, voice?, rate?}` -> one short text, synthesized while
      the request waits, returned as WAV.  This request waits 30 s: a voice that needs
      longer (XTTS on a CPU takes minutes) is answered `504` with what to do instead.

  The POSTs are JSON-only behind `WorkbenchWeb.Plugs.ApiGuard` (own origin + session
  cookie) and rate limited per owner (#93). `submit` and `speak` start synthesis and
  share the `:speech` bucket; the cheap `audio` and `stop` calls have their own
  `:speech_poll` bucket, so polling a long chapter never uses up the synthesis budget.
  Upstream calls time out after 30 s.

  If the service cannot be reached the page reads with the browser's own voice.
  """
  use WorkbenchWeb, :controller

  @timeout_ms 30_000
  # Bounds one request. The narrator's segments are at most 1,000 characters
  # (narration.js), so this never shortens a chapter or a session: they are read whole,
  # one segment per request. The voice service accepts up to 16,000 characters a job.
  @max_text_bytes 20_000

  @limits %{
    speech: [per_minute: 30, max_concurrent: 3],
    voices: [per_minute: 30, max_concurrent: 3],
    speech_poll: [per_minute: 600, max_concurrent: 8]
  }

  # Issue #232: this holds an upstream connection, so it is for pages of this app
  # and limited like the rest.
  def voices(conn, _params) do
    case get_session(conn, "owner_id") do
      owner when is_binary(owner) ->
        url = upstream("/voices")
        conn |> assign(:owner_id, owner) |> limited(:voices, &forward_json(&1, :get, url, nil))

      _ ->
        conn
        |> put_status(401)
        |> json(%{error: "no session: load a page of this app first"})
    end
  end

  def speak(conn, params) do
    case speech_body(params) do
      {:ok, body} -> limited(conn, :speech, &forward_audio(&1, :post, upstream("/speak"), body))
      {:error, status, message} -> conn |> put_status(status) |> json(%{error: message})
    end
  end

  @doc "Queue one segment of narration with the voice service (`/voice/submit`)."
  def submit(conn, params) do
    case speech_body(params) do
      {:ok, body} -> limited(conn, :speech, &forward_submit(&1, body))
      {:error, status, message} -> conn |> put_status(status) |> json(%{error: message})
    end
  end

  @doc "A queued segment: `202` while it is synthesized, then its WAV."
  def job_audio(conn, %{"job_id" => id}) do
    if job_id?(id),
      do: limited(conn, :speech_poll, &forward_job_audio(&1, id)),
      else: bad_job_id(conn)
  end

  @doc "Stop a segment the page will not play (`/voice/stop`)."
  def stop_job(conn, %{"job_id" => id}) do
    if job_id?(id),
      do: limited(conn, :speech_poll, &forward_stop(&1, id)),
      else: bad_job_id(conn)
  end

  defp speech_body(params) do
    text = Map.get(params, "text", "")
    voice = Map.get(params, "voice")
    rate = Map.get(params, "rate")

    cond do
      not (is_binary(text) and byte_size(text) > 0) ->
        {:error, 400, "text required"}

      byte_size(text) > @max_text_bytes ->
        {:error, 413, "text too long"}

      not (is_nil(voice) or is_binary(voice)) or not (is_nil(rate) or is_binary(rate)) ->
        {:error, 400, "voice and rate must be strings"}

      byte_size(voice || "") > 100 or byte_size(rate || "") > 20 ->
        {:error, 400, "voice or rate too long"}

      true ->
        body =
          %{text: text}
          |> maybe_put(:voice, voice)
          |> maybe_put(:rate, rate)
          |> Jason.encode!()

        {:ok, body}
    end
  end

  defp limited(conn, bucket, fun) do
    opts = Map.fetch!(@limits, bucket) ++ [client: WorkbenchWeb.ClientIp.key(conn)]

    case WorkbenchWeb.RateLimit.acquire(bucket, conn.assigns[:owner_id], opts) do
      {:ok, ref} ->
        try do
          fun.(conn)
        after
          WorkbenchWeb.RateLimit.release(ref)
        end

      {:error, {reason, retry}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(retry))
        |> put_status(429)
        |> json(%{error: "too many requests (#{reason})", retry_after: retry})
    end
  end

  # -------- the job API --------

  # The service's job ids are `secrets.token_urlsafe(16)`: 22 characters of
  # [A-Za-z0-9_-]. Anything else is refused before it can reach an upstream URL.
  defp job_id?(id) when is_binary(id) and byte_size(id) in 16..64 do
    for <<c <- id>>, reduce: true do
      ok -> ok and (c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c in [?-, ?_])
    end
  end

  defp job_id?(_), do: false

  defp bad_job_id(conn), do: conn |> put_status(400) |> json(%{error: "invalid job id"})

  defp forward_submit(conn, body) do
    case upstream_request(:post, "/voice/submit", body) do
      {:ok, 200, _headers, resp} ->
        case Jason.decode(resp) do
          # `audio_url` points at the voice service itself; the page fetches the audio
          # through /speech/audio, which adds the token where needed.
          {:ok, %{"job_id" => id} = job} when is_binary(id) ->
            json(conn, Map.take(job, ~w(job_id status queued_behind estimated_ms voice)))

          _ ->
            reply(conn, 502, "unexpected answer from the voice service")
        end

      # The service's queue is full (it holds 10 jobs for everyone): try again shortly.
      {:ok, 429, _headers, _resp} ->
        conn
        |> put_resp_header("retry-after", "2")
        |> put_status(429)
        |> json(%{error: "the voice service is busy", retry_after: 2})

      {:ok, status, _headers, resp} ->
        pass_through(conn, status, resp)

      {:error, _reason} ->
        unreachable(conn)
    end
  end

  defp forward_job_audio(conn, id) do
    case upstream_request(:get, "/voice/status/" <> id) do
      {:ok, 200, _headers, resp} ->
        case Jason.decode(resp) do
          {:ok, %{"status" => "done"}} ->
            forward_wav(conn, id)

          {:ok, %{"status" => s} = job} when s in ["queued", "synthesizing"] ->
            pending(conn, s, job["remaining_ms"])

          {:ok, %{"status" => "stopped"}} ->
            reply(conn, 410, "the job was stopped")

          {:ok, %{"status" => "error"}} ->
            reply(conn, 502, "synthesis failed")

          _ ->
            reply(conn, 502, "unexpected answer from the voice service")
        end

      {:ok, 404, _headers, _resp} ->
        reply(conn, 404, "unknown or expired job")

      {:ok, status, _headers, resp} ->
        pass_through(conn, status, resp)

      {:error, _reason} ->
        unreachable(conn)
    end
  end

  defp forward_wav(conn, id) do
    case upstream_request(:get, "/voice/play/" <> id <> ".wav") do
      {:ok, 200, headers, wav} ->
        conn
        |> put_resp_content_type("audio/wav", nil)
        |> put_resp_header("cache-control", "no-store")
        |> maybe_put_header("x-duration-ms", find_header(headers, "x-duration-ms"))
        |> send_resp(200, wav)

      # Status said done, so 425 means it was just being finished: ask again.
      {:ok, 425, _headers, _resp} ->
        pending(conn, "synthesizing")

      {:ok, 410, _headers, _resp} ->
        reply(conn, 410, "the job was stopped")

      {:ok, 404, _headers, _resp} ->
        reply(conn, 404, "unknown or expired job")

      {:ok, _status, _headers, _resp} ->
        reply(conn, 502, "synthesis failed")

      {:error, _reason} ->
        unreachable(conn)
    end
  end

  defp forward_stop(conn, id) do
    case upstream_request(:post, "/voice/stop/" <> id, "{}") do
      {:ok, status, _headers, resp} -> pass_through(conn, status, resp)
      {:error, _reason} -> unreachable(conn)
    end
  end

  # `remaining_ms` is the service's own estimate of the time left; passed on only when it
  # gave a plain number.
  defp pending(conn, status, remaining_ms \\ nil) do
    body =
      if is_integer(remaining_ms) and remaining_ms >= 0,
        do: %{status: status, remaining_ms: remaining_ms},
        else: %{status: status}

    conn |> put_status(202) |> json(body)
  end

  defp reply(conn, status, message), do: conn |> put_status(status) |> json(%{error: message})

  defp unreachable(conn), do: reply(conn, 503, "speech upstream unreachable")

  # The service answers JSON; anything else is reported by status only.
  defp pass_through(conn, status, resp) do
    case Jason.decode(resp) do
      {:ok, decoded} when is_map(decoded) -> conn |> put_status(status) |> json(decoded)
      _ -> reply(conn, status, "the voice service answered #{status}")
    end
  end

  defp maybe_put_header(conn, _name, nil), do: conn
  defp maybe_put_header(conn, name, value), do: put_resp_header(conn, name, to_string(value))

  # -------- internals --------
  # Uses OTP's built-in :httpc (inets) to avoid adding a Finch dep.

  defp upstream(path) do
    host = Application.get_env(:workbench_web, :voice_http_host, "127.0.0.1")

    # `start_suite` starts the voice service on SPEAK_PORT when that is set.
    port =
      Application.get_env(:workbench_web, :voice_http_port) || System.get_env("SPEAK_PORT") ||
        7712

    "http://#{host}:#{port}#{path}"
  end

  # How long one upstream request is waited for (`config :workbench_web,
  # :voice_http_timeout_ms` overrides it; the tests shorten it).
  defp timeout_ms, do: Application.get_env(:workbench_web, :voice_http_timeout_ms, @timeout_ms)

  defp limit_seconds do
    ms = timeout_ms()
    if rem(ms, 1000) == 0, do: div(ms, 1000), else: ms / 1000
  end

  defp ensure_inets do
    _ = Application.ensure_all_started(:inets)
    _ = Application.ensure_all_started(:ssl)
    :ok
  end

  @doc """
  Headers sent to the voice service.

  The voice service is secure by default and needs `Authorization: Bearer
  <VOICE_API_TOKEN>` (#22). The token is read from the environment on every call
  (never compiled in, logged, or sent to the browser); with no token configured no
  header is added and the service will answer 503/401.
  """
  @spec upstream_headers() :: [{charlist(), charlist()}]
  def upstream_headers do
    base = [{~c"content-type", ~c"application/json"}]

    case System.get_env("VOICE_API_TOKEN") do
      token when is_binary(token) and token != "" ->
        [{~c"authorization", String.to_charlist("Bearer " <> token)} | base]

      _ ->
        base
    end
  end

  defp upstream_request(method, path, body \\ nil) do
    ensure_inets()
    url = String.to_charlist(upstream(path))
    headers = upstream_headers()

    request =
      case method do
        :get -> {url, headers}
        :post -> {url, headers, ~c"application/json", body || ""}
      end

    opts = [timeout: timeout_ms(), connect_timeout: 2_000]

    case :httpc.request(method, request, opts, body_format: :binary) do
      {:ok, {{_, status, _}, resp_headers, resp_body}} -> {:ok, status, resp_headers, resp_body}
      {:error, reason} -> {:error, reason}
    end
  end

  defp forward_json(conn, method, url, body) do
    ensure_inets()
    headers = upstream_headers()

    request =
      case method do
        :get -> {String.to_charlist(url), headers}
        :post -> {String.to_charlist(url), headers, ~c"application/json", body || ""}
      end

    opts = [timeout: timeout_ms(), connect_timeout: 2_000]

    case :httpc.request(method, request, opts, body_format: :binary) do
      {:ok, {{_, status, _}, _resp_headers, resp_body}} ->
        # Every lesson page asks for the voices, which hardly ever change; without this,
        # leafing through lessons quickly ran into the rate limit.
        cache = if status == 200, do: "private, max-age=300", else: "no-store"

        conn
        |> put_resp_content_type("application/json")
        |> put_resp_header("cache-control", cache)
        |> send_resp(status, resp_body)

      {:error, err} ->
        conn
        |> put_status(503)
        |> json(%{error: "speech upstream unreachable", detail: inspect(err)})
    end
  end

  defp forward_audio(conn, method, url, body) do
    ensure_inets()
    headers = upstream_headers()

    request =
      case method do
        :get -> {String.to_charlist(url), headers}
        :post -> {String.to_charlist(url), headers, ~c"application/json", body || ""}
      end

    opts = [timeout: timeout_ms(), connect_timeout: 2_000]

    case :httpc.request(method, request, opts, body_format: :binary) do
      {:ok, {{_, 200, _}, resp_headers, audio}} ->
        ctype = find_header(resp_headers, "content-type") || "audio/wav"

        conn
        |> put_resp_content_type(to_string(ctype))
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(200, audio)

      # The service ran out of its own time for this voice: its answer says which limit
      # and what to do.
      {:ok, {{_, 504, _}, _resp_headers, resp_body}} ->
        pass_through(conn, 504, resp_body)

      {:ok, {{_, status, _}, _resp_headers, resp_body}} ->
        conn |> put_status(status) |> send_resp(status, resp_body)

      # This request gave up waiting; the service may still be at work on it.
      {:error, :timeout} ->
        conn
        |> put_status(504)
        |> json(%{
          error: "synthesis_timed_out",
          limit_s: limit_seconds(),
          detail:
            "The voice did not finish within #{limit_seconds()} s, the longest this " <>
              "request waits. A voice that is slower than real time on this machine (XTTS on a " <>
              "CPU takes minutes for a sentence) cannot answer one request: use a Piper voice, " <>
              "or send the text as a job (POST /speech/submit, then POST /speech/audio/:job_id), " <>
              "which waits for it as long as it takes."
        })

      {:error, err} ->
        conn
        |> put_status(503)
        |> json(%{error: "speech upstream unreachable", detail: inspect(err)})
    end
  end

  defp find_header(headers, name) do
    name = String.downcase(name)

    Enum.find_value(headers, fn
      {k, v} when is_list(k) ->
        if String.downcase(List.to_string(k)) == name, do: v

      {k, v} when is_binary(k) ->
        if String.downcase(k) == name, do: v

      _ ->
        nil
    end)
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)
end
