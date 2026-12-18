defmodule WorkbenchWeb.UberHelpController do
  @moduledoc """
  Embedded Qwen "uber help" tutor endpoint.

  Thin shell — the real work lives in:

    * `WorkbenchWeb.Qwen.PageContext`  — params map → per-page context packet
    * `WorkbenchWeb.Qwen.SystemPrompt` — packet → Qwen system prompt
    * `WorkbenchWeb.Qwen.Client`       — httpc call to the local Qwen server
    * `WorkbenchWeb.Qwen.EpisodeSnap`  — live labs/studio snapshot

  Request:   POST /api/uber-help  {user_msg, page_type?, page_key?, route?,
                                   page_title?, path?, seed?,
                                   chapter?, session?, session_id?, recipe?}
  Response:  200 {reply, latency_ms, port}
             400 {error: "user_msg required"}
             502 {error: "qwen malformed response"}
             503 {error: "qwen offline" | "qwen upstream unreachable", hint: "..."}
             504 {error: "qwen timed out", hint: "..."} (running, but slower than the limit)
  """
  use WorkbenchWeb, :controller

  alias WorkbenchWeb.Qwen.{PageContext, SystemPrompt, Client}
  alias WorkbenchWeb.RateLimit

  # Issues #21/#88/#100/#163: the route sits outside the CSRF pipeline, so
  # `WorkbenchWeb.Plugs.ApiGuard` (router) enforces an exact JSON content-type,
  # an own-origin `Origin` and a session cookie (401 otherwise). Here we bound
  # the request: every client string is length-capped and type-checked, the
  # caller is rate limited per owner, concurrency is capped globally, and the
  # model call gets a short timeout.
  @max_user_msg_bytes 8_000
  @max_field_bytes 2_000
  @string_fields ~w(page_type page_key route page_title path seed session_id recipe)
  @int_or_string_fields ~w(chapter session)
  @per_minute 12
  @max_concurrent 2

  def ask(conn, params) do
    user_msg = Map.get(params, "user_msg", "")

    cond do
      not is_binary(user_msg) or byte_size(user_msg) == 0 ->
        conn |> put_status(400) |> json(%{error: "user_msg required"})

      byte_size(user_msg) > @max_user_msg_bytes ->
        conn |> put_status(413) |> json(%{error: "user_msg too long"})

      true ->
        case validate_fields(params) do
          :ok -> rate_limited(conn, params, user_msg)
          {:error, status, msg} -> conn |> put_status(status) |> json(%{error: msg})
        end
    end
  end

  defp validate_fields(params) do
    Enum.find_value(@string_fields ++ @int_or_string_fields, :ok, fn key ->
      case Map.get(params, key) do
        nil ->
          nil

        v when is_binary(v) and byte_size(v) > @max_field_bytes ->
          {:error, 413, "#{key} too long"}

        v when is_binary(v) ->
          nil

        v when is_integer(v) and key in @int_or_string_fields ->
          nil

        _ ->
          {:error, 400, "#{key} must be a string"}
      end
    end)
  end

  defp rate_limited(conn, params, user_msg) do
    owner = conn.assigns[:owner_id]

    case RateLimit.acquire(:uber_help, owner,
           per_minute: @per_minute,
           client: WorkbenchWeb.ClientIp.key(conn),
           max_concurrent: @max_concurrent
         ) do
      {:ok, ref} ->
        try do
          do_ask(conn, params, user_msg)
        after
          RateLimit.release(ref)
        end

      {:error, {reason, retry}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(retry))
        |> put_status(429)
        |> json(%{error: "too many requests (#{reason})", retry_after: retry})
    end
  end

  defp do_ask(conn, params, user_msg) do
    # Live snapshots (episode, agent instance) are only built for what this
    # browser owns (issue #88): the owner id comes from the signed session,
    # never from the request body.
    packet = PageContext.build(params, owner_id: conn.assigns[:owner_id])
    sys_prompt = SystemPrompt.render(packet)

    timeout = Application.get_env(:workbench_web, :uber_help_timeout_ms, 45_000)

    case Client.chat(sys_prompt, user_msg, timeout: timeout) do
      {:ok, reply} ->
        json(conn, reply)

      {:error, :offline} ->
        conn |> put_status(503) |> json(Client.offline_response())

      {:error, :unreachable} ->
        conn
        |> put_status(503)
        |> json(%{
          error: "qwen upstream unreachable",
          hint: "./Qwen3.6/scripts/start_qwen.ps1"
        })

      {:error, :timeout} ->
        conn
        |> put_status(504)
        |> json(%{
          error: "qwen timed out",
          hint:
            "Qwen is running but did not answer within #{div(timeout, 1000)} s. Ask again: " <>
              "on a slow machine the first question on a page takes the longest."
        })

      {:error, :unauthorized} ->
        conn
        |> put_status(503)
        |> json(%{
          error: "qwen refused the API key",
          hint: "Start the workbench with the same QWEN_API_KEY as the model server."
        })

      {:error, :malformed} ->
        conn |> put_status(502) |> json(%{error: "qwen malformed response"})

      {:error, {:upstream, status, detail}} ->
        # An upstream 3xx (or odd 2xx) is not this endpoint's answer.
        status_out = if status in 400..599, do: status, else: 502
        conn |> put_status(status_out) |> json(%{error: "qwen #{status}", detail: detail})
    end
  end
end
