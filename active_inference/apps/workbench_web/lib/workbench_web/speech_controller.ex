defmodule WorkbenchWeb.SpeechController do
  @moduledoc """
  Reverse-proxy for the ClaudeSpeak HTTP TTS wrapper.  Browsers call
  `POST /speech/speak` with `{text, voice?, rate?}`; we forward to
  `http://127.0.0.1:7712/speak` and stream the `audio/wav` body back.

  Also exposes:
    * `GET /speech/voices`    → list of voices (JSON; needs the session cookie),
    * `POST /speech/narrate/chapter/:num` → narrate a whole chapter (convenience;
      reads the chunked chapter TXT, truncates to 12 000 chars, returns WAV).

  `speak` and `narrate` are JSON-only POSTs behind `WorkbenchWeb.Plugs.ApiGuard`
  (own origin + session cookie), rate limited per owner, with a 30 s upstream
  timeout (issue #93).

  If the upstream is unreachable, the browser's `Narrator` JS hook falls
  back to `SpeechSynthesisUtterance` silently.
  """
  use WorkbenchWeb, :controller

  alias WorkbenchWeb.Book.Chapters

  @timeout_ms 30_000
  # Issue #93: a page of narration, not a book. The JS already slices to 5000.
  @max_text_bytes 20_000
  @max_narrate_chars 12_000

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
    text = Map.get(params, "text", "")
    voice = Map.get(params, "voice")
    rate = Map.get(params, "rate")

    cond do
      not (is_binary(text) and byte_size(text) > 0) ->
        conn |> put_status(400) |> json(%{error: "text required"})

      byte_size(text) > @max_text_bytes ->
        conn |> put_status(413) |> json(%{error: "text too long"})

      not (is_nil(voice) or is_binary(voice)) or not (is_nil(rate) or is_binary(rate)) ->
        conn |> put_status(400) |> json(%{error: "voice and rate must be strings"})

      byte_size(voice || "") > 100 or byte_size(rate || "") > 20 ->
        conn |> put_status(400) |> json(%{error: "voice or rate too long"})

      true ->
        body =
          %{text: text}
          |> maybe_put(:voice, voice)
          |> maybe_put(:rate, rate)
          |> Jason.encode!()

        url = upstream("/speak")
        limited(conn, &forward_audio(&1, :post, url, body))
    end
  end

  defp limited(conn, bucket \\ :speech, fun) do
    case WorkbenchWeb.RateLimit.acquire(bucket, conn.assigns[:owner_id],
           per_minute: 30,
           max_concurrent: 3,
           client: WorkbenchWeb.ClientIp.key(conn)
         ) do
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

  def narrate_chapter(conn, %{"num" => num}) do
    case Chapters.get(num) do
      nil ->
        conn |> put_status(404) |> json(%{error: "unknown chapter"})

      chapter ->
        path =
          Path.join([
            Application.app_dir(:workbench_web, "priv"),
            "book/chapters",
            if(chapter.num == 0, do: "preface.txt", else: "ch#{pad(chapter.num)}.txt")
          ])

        case File.read(path) do
          {:ok, text} ->
            truncated = String.slice(text, 0, @max_narrate_chars)
            body = Jason.encode!(%{text: truncated})
            url = upstream("/speak")
            limited(conn, &forward_audio(&1, :post, url, body))

          {:error, _} ->
            conn |> put_status(500) |> json(%{error: "chapter text not chunked yet"})
        end
    end
  end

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

  defp forward_json(conn, method, url, body) do
    ensure_inets()
    headers = upstream_headers()

    request =
      case method do
        :get -> {String.to_charlist(url), headers}
        :post -> {String.to_charlist(url), headers, ~c"application/json", body || ""}
      end

    opts = [timeout: @timeout_ms, connect_timeout: 2_000]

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

    opts = [timeout: @timeout_ms, connect_timeout: 2_000]

    case :httpc.request(method, request, opts, body_format: :binary) do
      {:ok, {{_, 200, _}, resp_headers, audio}} ->
        ctype = find_header(resp_headers, "content-type") || "audio/wav"

        conn
        |> put_resp_content_type(to_string(ctype))
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(200, audio)

      {:ok, {{_, status, _}, _resp_headers, resp_body}} ->
        conn |> put_status(status) |> send_resp(status, resp_body)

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

  defp pad(n) when n < 10, do: "0#{n}"
  defp pad(n), do: "#{n}"
end
