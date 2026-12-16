defmodule WorkbenchWeb.Plugs.LearningPath do
  @moduledoc """
  Reads the `suite_path` cookie (set by the Learning Shell and the hub
  picker) and assigns it to the connection under `:learning_path`, plus
  mirrors it into the session so LiveView mounts see it.

  Valid values: `"kid" | "real" | "equation" | "derivation"`. Anything
  else falls back to `"real"` — the broadest on-ramp.

  The cookie is user-preference only — no auth, no PII.
  """

  @behaviour Plug
  @valid ~w(kid real equation derivation)
  @default "real"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = Plug.Conn.fetch_cookies(conn)

    raw =
      conn.req_cookies
      |> Map.get("suite_path", @default)
      |> to_string()

    path = if raw in @valid, do: raw, else: @default

    progress_raw =
      conn.req_cookies
      |> Map.get("suite_progress", "")
      |> compact_progress()

    conn
    |> Plug.Conn.put_session(:suite_path, path)
    |> Plug.Conn.put_session(:suite_progress, progress_raw)
    |> Plug.Conn.assign(:learning_path, path)
  end

  # Issue #109: the whole session lives in ONE signed cookie capped at 4096
  # bytes, so the (client-controlled, up to ~4 KB) `suite_progress` cookie must
  # never be copied into it verbatim. Keep only what the progress page can use:
  # `{"<chapter>": [<done session ordinals>]}` for known chapters/sessions --
  # a few hundred bytes at most, whatever the client sent.
  @max_raw_progress 32_768

  defp compact_progress(raw) when is_binary(raw) and byte_size(raw) <= @max_raw_progress do
    with {:ok, map} when is_map(map) <- raw |> URI.decode() |> Jason.decode() do
      compact =
        for ch <- WorkbenchWeb.Book.Chapters.all(),
            sessions = Map.get(map, to_string(ch.num)),
            is_map(sessions) or is_list(sessions),
            done =
              for(
                s <- WorkbenchWeb.Book.Sessions.for_chapter(ch.num),
                done?(sessions, s.slug),
                do: s.ordinal
              ),
            done != [],
            into: %{} do
          {to_string(ch.num), done}
        end

      Jason.encode!(compact)
    else
      _ -> ""
    end
  rescue
    _ -> ""
  end

  defp compact_progress(_), do: ""

  # The cookie lists the done slugs of a chapter; cookies written before that
  # hold `{"<slug>": {"done": true}}`.
  defp done?(slugs, slug) when is_list(slugs), do: slug in slugs
  defp done?(sessions, slug), do: match?(%{"done" => true}, Map.get(sessions, slug))
end
